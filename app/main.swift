import Cocoa
import IOKit.pwr_mgt
import ServiceManagement
import WebKit

final class App: NSObject, NSApplicationDelegate, WKUIDelegate, WKNavigationDelegate, NSMenuDelegate, WKScriptMessageHandler {
    var window: NSWindow!, web: WKWebView!, item: NSStatusItem!
    let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
    var server: Server!

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenus()
        let conf = WKWebViewConfiguration()
        conf.userContentController.add(self, name: "folder")
        web = WKWebView(frame: .zero, configuration: conf)
        web.uiDelegate = self
        web.navigationDelegate = self
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "TomeDrop"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true  // the sidebar runs up behind the window buttons
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 600, height: 420)
        window.contentView = web
        window.center()
        window.setFrameAutosaveName("main")
        do {
            let lib = try Library()
            server = try Server(lib, page: Bundle.main.url(forResource: "gui", withExtension: "html")!, ports: 8765...8784)
            server.start()
            DispatchQueue.global().async { lib.start() }  // macOS may ask for folder access here
            web.load(URLRequest(url: URL(string: "http://localhost:\(server.port)/")!))
        } catch { return fail(error.localizedDescription) }
        // Keep serving while plugged in; macOS ignores this on battery.
        var id: IOPMAssertionID = 0
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Sharing books with e-readers" as CFString, &id)
        show()
    }

    func fail(_ text: String) {
        let a = NSAlert()
        a.messageText = "TomeDrop could not start"
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
        NSApp.terminate(nil)
    }

    @objc func show() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool { show(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            let a = NSAlert(error: error); a.runModal()
        }
    }
    func menuNeedsUpdate(_ m: NSMenu) { login.state = SMAppService.mainApp.status == .enabled ? .on : .off }

    func buildMenus() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "books.vertical", accessibilityDescription: "TomeDrop")
        let m = NSMenu()
        m.delegate = self
        m.addItem(withTitle: "Show TomeDrop", action: #selector(show), keyEquivalent: "").target = self
        login.target = self
        m.addItem(login)
        m.addItem(.separator())
        m.addItem(withTitle: "Quit TomeDrop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        item.menu = m

        let bar = NSMenu()
        func add(_ title: String, _ rows: [(String, Selector, String)]) {
            let sub = NSMenu(title: title), top = NSMenuItem()
            for (t, s, k) in rows { sub.addItem(withTitle: t, action: s, keyEquivalent: k) }
            top.submenu = sub
            bar.addItem(top)
        }
        add("TomeDrop", [("Hide TomeDrop", #selector(NSApplication.hide(_:)), "h"),
                        ("Quit TomeDrop", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"),
                     ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
                     ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"),
                       ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        NSApp.mainMenu = bar
    }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        let o = NSOpenPanel()
        o.canChooseDirectories = true
        o.canChooseFiles = false
        o.prompt = "Watch"
        if let p = m.body as? String { o.directoryURL = URL(fileURLWithPath: p) }
        o.beginSheetModal(for: window) { r in
            guard r == .OK, let u = o.url else { return }
            self.web.callAsyncJavaScript("await setFolder(p)", arguments: ["p": u.path], in: nil, in: .page)
        }
    }

    // The web page's file picker needs a native counterpart.
    func webView(_ w: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame f: WKFrameInfo,
                 completionHandler done: @escaping ([URL]?) -> Void) {
        let o = NSOpenPanel()
        o.allowsMultipleSelection = p.allowsMultipleSelection
        o.beginSheetModal(for: window) { done($0 == .OK ? o.urls : nil) }
    }
}

#if TESTING
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--positions" {  // checks conversion on real books, read-only
    for path in CommandLine.arguments.dropFirst(2) {
        do {
            let r = try Positions(URL(fileURLWithPath: path)).selfCheck(every: 7)
            print(r.wrong.isEmpty ? "ok" : "WRONG", "tried", r.tried, "wrong", r.wrong.count, "unread", r.unread, r.wrong.first ?? "")
            if ProcessInfo.processInfo.environment["SAMPLES"] != nil { r.samples.forEach { print($0) } }
        } catch { print("skipped", error.localizedDescription) }
    }
    exit(0)
}
let e = ProcessInfo.processInfo.environment, port = UInt16(e["TOMEDROP_PORT"]!)!
let testLib = try Library()
let testServer = try Server(testLib, page: URL(fileURLWithPath: e["TOMEDROP_PAGE"]!), ports: port...port)
testServer.start()
testLib.start()
dispatchMain()
#else
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
#endif
