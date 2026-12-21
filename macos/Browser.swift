import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

typealias Object = [String: Any]
let files = FileManager.default
let resources = Bundle.main.resourceURL!
let home = URL(string: "klever://shell/index.html")!
func asset(_ name: String) -> String {
    (try? String(contentsOf: resources.appendingPathComponent(name), encoding: .utf8)) ?? ""
}
func web(_ s: String) -> URL? {
    guard let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
        let h = u.host, !h.isEmpty, h != "ui.klever.invalid", u.user == nil, u.password == nil
    else { return nil }
    return u
}
func now() -> String { ISO8601DateFormatter().string(from: Date()) }

// Keep WebKit producing real animation frames on an occluded CI desktop.
// The user-facing app always uses the system window's scheduling behavior.
@MainActor final class CheckWindow: NSWindow {
    override var occlusionState: NSWindow.OcclusionState { [.visible] }
}
@MainActor final class Handle: NSView {
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: event) }
    }
}
@MainActor final class Cover: NSView {
    var skip: (() -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { skip?() }
}

@MainActor
final class Browser: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler, WKURLSchemeHandler
{
    let mode =
        Bundle.main.bundleIdentifier?.hasSuffix(".check") == true
        ? "--all"
        : CommandLine.arguments.first(where: {
            ["--smoke", "--frames", "--bench", "--all", "--startup-check", "--google-check"].contains($0)
        }) ?? ""
    var test: Bool { !mode.isEmpty }
    lazy var profile: URL =
        test
        ? files.temporaryDirectory.appendingPathComponent("Klever-" + UUID().uuidString)
        : files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "Klever/Profile")
    var dataFile: URL { profile.appendingPathComponent("profile.json") }
    var wallpaper: URL { profile.appendingPathComponent("wallpaper.jpg") }
    lazy var siteData: WKWebsiteDataStore = test ? .nonPersistent() : .default()
    var settings = Object(), history = [Object](), transfers = [Object]()
    var searchUserAgent: String?
    var blocked = true, exceptions = [String]()
    var filters = [WKContentRuleList](), installing = true, shieldError = ""
    lazy var filterInfo =
        (try? JSONSerialization.jsonObject(with: Data(asset("filters.json").utf8)) as? Object) ?? [:]
    var operations = [String: WKDownload](), resumes = [String: Data]()
    var downloadTimer: Timer?
    var saving: Timer?, sleepTimer: Timer?, mediaTimer: Timer?
    var window: NSWindow!, shell: WKWebView!
    var root = NSView(), handle = Handle(), cover: Cover?
    var dims = [56, 92, 0, 0, 0, 0]
    var tabs = [Tab](), selected: Tab!, closed = [String](), counter = 0
    var focusNew = false, ready = false, painted = false, queued = false, sweeping = false, quitting = false
    var full: Bool { window.styleMask.contains(.fullScreen) }
    var testingStarted = false, issues = [String](), results = [String]()
    var monitor: Any?
    lazy var reportFolder: URL =
        Bundle.main.bundleIdentifier?.hasSuffix(".check") == true
        ? Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("validation")
        : URL(fileURLWithPath: files.currentDirectoryPath)
    func applicationDidFinishLaunching(_ note: Notification) {
        do {
            try files.createDirectory(
                at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if test { try files.createDirectory(at: reportFolder, withIntermediateDirectories: true) }
            if files.fileExists(atPath: dataFile.path) {
                let data = try Data(contentsOf: dataFile)
                guard let saved = try JSONSerialization.jsonObject(with: data) as? Object else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                load(saved)
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Не удалось открыть профиль Клевера"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        if tabs.isEmpty { selected = appendTab("") }
        setMenus()
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = NSRect(x: 0, y: 0, width: min(1280, screen.width - 20), height: min(820, screen.height - 20))
        let style: NSWindow.StyleMask = [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView]
        window =
            test
            ? CheckWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
            : NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Клевер"
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.backgroundColor = NSColor(srgbRed: 0.05, green: 0.08, blue: 0.13, alpha: 1)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 820, height: 560)
        window.center()
        if !test { window.setFrameAutosaveName("KleverMain") }
        window.contentView = root
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "klever")
        config.setURLSchemeHandler(self, forURLScheme: "klever")
        shell = WKWebView(frame: root.bounds, configuration: config)
        shell.underPageBackgroundColor = window.backgroundColor
        shell.navigationDelegate = self
        shell.autoresizingMask = [.width, .height]
        root.addSubview(shell)
        root.addSubview(handle)
        window.delegate = self
        if settings["welcome"] as? Bool != false { greet() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window == self.window else { return e }
            if self.cover != nil {
                self.skip()
                return nil
            }
            return self.key(e) ? nil : e
        }
        shell.load(URLRequest(url: home))
        if test {
            log("macOS " + ProcessInfo.processInfo.operatingSystemVersionString + " " + mode)
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) { self.complete("FAIL · timeout") }
        }
        Task { await installFilters() }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.sweep() }
        }
        mediaTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.mediaStates() }
        }
    }

    func load(_ saved: Object) {
        settings = saved["options"] as? Object ?? [:]
        history = saved["history"] as? [Object] ?? []
        transfers = (saved["transfers"] as? [Object] ?? []).map { row in
            var item = row
            if ["active", "paused"].contains(row["status"] as? String ?? "") { item["status"] = "stopped" }
            return item
        }
        blocked = saved["blockAds"] as? Bool ?? true
        exceptions = saved["allowedSites"] as? [String] ?? []
        if settings["restore"] as? Bool == true {
            for s in saved["session"] as? [String] ?? [] { _ = appendTab(web(s) == nil ? "" : s) }
            if !tabs.isEmpty { selected = tabs[min(max(0, saved["active"] as? Int ?? 0), tabs.count - 1)] }
        }
    }
    func dirty() {
        saving?.invalidate()
        saving = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.save() }
        }
    }
    func save() {
        guard ready else { return }
        let snapshot: Object = [
            "options": settings, "history": history, "transfers": transfers,
            "session": settings["restore"] as? Bool == true ? tabs.map { $0.url } : [],
            "active": tabs.firstIndex(where: { $0 === selected }) ?? 0, "blockAds": blocked,
            "allowedSites": exceptions,
        ]
        do { try JSONSerialization.data(withJSONObject: snapshot).write(to: dataFile, options: .atomic) } catch {
            toast("Не удалось сохранить настройки. " + error.localizedDescription)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) {
        quitting = true
        save()
        if test { try? files.removeItem(at: profile) }
    }
    func windowDidResize(_ n: Notification) { place() }
    func windowDidEnterFullScreen(_ n: Notification) {
        send(["full": true])
        place()
    }
    func windowDidExitFullScreen(_ n: Notification) {
        send(["full": false])
        place()
    }
    func place() {
        let box = root.bounds
        let d = dims.map { CGFloat($0) }
        handle.frame = full ? .zero : NSRect(x: d[3], y: box.height - d[5], width: d[4], height: d[5])
        selected?.view?.frame =
            full
            ? box
            : NSRect(x: d[0], y: 0, width: max(1, box.width - d[0] - d[2]), height: max(1, box.height - d[1]))
    }
    func greet() {
        guard cover == nil else { return }
        let view = Cover(frame: root.bounds)
        view.autoresizingMask = [.width, .height]
        view.wantsLayer = true
        let names = ["dusk", "stag", "bay", "blossom", "coast", "midnight", "aurora"]
        let i = settings["theme"] as? Int ?? 0
        view.layer?.contents = NSImage(
            contentsOf: resources.appendingPathComponent(names[names.indices.contains(i) ? i : 0] + ".jpg"))
        view.layer?.contentsGravity = .resizeAspectFill
        let shade = NSView(frame: view.bounds)
        shade.wantsLayer = true
        shade.autoresizingMask = [.width, .height]
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.4).cgColor
        view.addSubview(shade)
        let title = NSTextField(labelWithString: "Клевер")
        title.font = .systemFont(ofSize: 54, weight: .bold)
        title.textColor = .white
        title.sizeToFit()
        let mark = NSImageView(
            image: NSImage(contentsOf: resources.appendingPathComponent("Clover.icns")) ?? NSImage())
        mark.imageScaling = .scaleProportionallyUpOrDown
        let stack = NSStackView(views: [mark, title])
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            mark.widthAnchor.constraint(equalToConstant: 62), mark.heightAnchor.constraint(equalToConstant: 62),
        ])
        view.skip = { [weak self] in self?.skip() }
        root.addSubview(view)
        cover = view
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak view] in
            guard self.cover === view, let view else { return }
            NSAnimationContext.runAnimationGroup(
                { ctx in
                    ctx.duration =
                        self.settings["eco"] as? Bool == true || self.settings["motion"] as? Bool == false
                            || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.32
                    view.animator().alphaValue = 0
                }, completionHandler: { Task { @MainActor in if self.cover === view { self.skip() } } })
        }
    }
    func skip() {
        cover?.removeFromSuperview()
        cover = nil
    }
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let u = task.request.url, u.host == "shell" else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        let name = u.lastPathComponent
        var mime = "image/jpeg"
        var data: Data?
        if u == home {
            mime = "text/html"
            let nonce = UUID().uuidString
            let policy =
                "default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'unsafe-inline'; font-src klever:; img-src klever: data:; base-uri 'none'; form-action 'none'"
            let html = asset("index.html").replacingOccurrences(of: "KLEVER_NONCE", with: nonce)
                .replacingOccurrences(
                    of: "<head>", with: "<head><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
                )
            data = Data(html.utf8)
        } else if name == "wallpaper" {
            data = try? Data(contentsOf: wallpaper)
        } else if name == "Manrope.ttf" || name.hasSuffix(".jpg") {
            if name.hasSuffix(".ttf") { mime = "font/ttf" }
            data = try? Data(contentsOf: resources.appendingPathComponent(name))
        }
        guard let content = data else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(
            URLResponse(
                url: u, mimeType: mime, expectedContentLength: content.count,
                textEncodingName: mime == "text/html" ? "utf-8" : nil))
        task.didReceive(content)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    func send(_ m: Object) {
        guard ready, !quitting else { return }
        shell.callAsyncJavaScript("window.kleverReceive(payload)", arguments: ["payload": m], in: nil, in: .page) {
            [weak self] result in
            if case .failure(let e) = result { self?.issue("UI: " + String(describing: e)) }
        }
    }
    func issue(_ text: String) {
        if test {
            issues.append(text)
            log("ERROR " + text)
        } else {
            NSLog("%@", text)
        }
    }
    func toast(_ s: String) { send(["toast": s]) }
    func ui(_ name: String) {
        if full { window.toggleFullScreen(nil) }
        window.makeFirstResponder(shell)
        syncNow()
        send(["action": name])
    }
    func userContentController(_ controller: WKUserContentController, didReceive msg: WKScriptMessage) {
        guard msg.webView === shell, msg.frameInfo.isMainFrame, msg.frameInfo.request.url == home,
            let m = msg.body as? Object, let cmd = m["cmd"] as? String
        else { return }
        let arg = m["arg"]
        let s = arg as? String ?? ""
        let t = tabs.first { $0.id == arg as? Int }
        let page = selected?.view
        switch cmd {
        case "uiError": issue(s)
        case "ready":
            searchUserAgent = Self.desktopSearchAgent(s)
            ready = true
            if test {
                log("UI · ready")
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.startChecks() }
            }
            send([
                "init": true, "options": settings, "history": history,
                "wallpaper": files.fileExists(atPath: wallpaper.path), "maximized": window.isZoomed,
            ])
            publishTransfers()
            shieldState()
            select(selected)
        case "painted":
            painted = true
            if test { log("UI · painted") }
            startChecks()
        case "layout":
            if let a = arg as? [Int], a.count == 6 {
                dims = a
                place()
            }
        case "options":
            if let value = arg as? Object {
                settings = value
                dirty()
                if settings["sleep"] as? Int == 0 {
                    for tab in tabs where tab.asleep { wake(tab) }
                    sync()
                }
            }
        case "welcome": greet()
        case "about":
            send([
                "about": "1.0.0 · Mac · сборка " + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"),
                "runtime": Bundle(for: WKWebView.self).infoDictionary?["CFBundleVersion"] as? String ?? "Safari",
                "notices": [
                    "Клевер для macOS":
                        "Клевер 1.0.0 · dlsi13 · github.com/dlsi13/klever-browser\nНеофициальная версия для macOS. Системный WebKit Apple.",
                    "Manrope": asset("OFL.txt"),
                    "Фильтры": asset("NOTICE.md") + "\nСписки адаптированы для WebKit (CC BY-SA 3.0).",
                ],
            ])
        case "shield": configureShield(s)
        case "transfer": if let obj = arg as? Object { transfer(obj) }
        case "clearData":
            siteData.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                self.clearHistory()
                self.toast("Данные сайтов и история очищены")
            }
        case "clearHistory": clearHistory()
        case "forget":
            history.removeAll { $0["url"] as? String == s }
            dirty()
            send(["history": history])
        case "pickWallpaper":
            let picker = NSOpenPanel()
            picker.allowedContentTypes = [.jpeg, .png, .heic, .bmp, .webP, .tiff]
            picker.beginSheetModal(for: window) { response in
                if response == .OK, let u = picker.url { self.importImage(u) }
            }
        case "resetWallpaper":
            do {
                if files.fileExists(atPath: wallpaper.path) { try files.removeItem(at: wallpaper) }
                send(["wallpaper": false])
            } catch { toast(error.localizedDescription) }
        case "new": newTab()
        case "open": navigate(selected, s)
        case "newUrl": if web(s) != nil { newTab(s) }
        case "select": if let t { select(t) }
        case "close": if let t { closeTab(t) }
        case "move":
            if let ids = arg as? [Int], ids.count == 2, let i = tabs.firstIndex(where: { $0.id == ids[0] }),
                let j = tabs.firstIndex(where: { $0.id == ids[1] })
            {
                let moved = tabs.remove(at: i)
                tabs.insert(moved, at: j)
                sync()
                dirty()
            }
        case "keep":
            selected.keep.toggle()
            sync()
        case "mute": if let t { mute(t) }
        case "restore": reopen()
        case "back": page?.goBack()
        case "forward": page?.goForward()
        case "reload": reload()
        case "archive": NSWorkspace.shared.open(files.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
        case "zoom": if let z = arg as? Double { zoom(z) }
        case "focus": window.makeFirstResponder(page ?? shell)
        case "min": window.miniaturize(nil)
        case "max":
            window.zoom(nil)
            send(["maximized": window.isZoomed])
        case "full": window.toggleFullScreen(nil)
        case "quit": window.performClose(nil)
        default: break
        }
    }
    func clearHistory() {
        history = []
        send(["history": history])
        dirty()
    }
    func importImage(_ url: URL) {
        guard let n = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, n <= 32 * 1024 * 1024,
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Double,
            let h = props[kCGImagePropertyPixelHeight] as? Double,
            w * h <= 50_000_000,
            let thumb = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 3200,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary),
            let jpeg = NSBitmapImageRep(cgImage: thumb).representation(
                using: .jpeg, properties: [.compressionFactor: 0.91])
        else {
            toast("Выберите изображение до 32 МБ и 50 Мп")
            return
        }
        do {
            try jpeg.write(to: wallpaper, options: .atomic)
            send(["wallpaper": true])
        } catch { toast(error.localizedDescription) }
    }
}
