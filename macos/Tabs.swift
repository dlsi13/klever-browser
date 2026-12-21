import AppKit
import WebKit

@MainActor final class Tab {
    let id: Int
    var url: String, title = "", restoreURL = "", scroll = 0
    var view: WKWebView?, observations = [NSKeyValueObservation]()
    var filtered = false, asleep = false, parked = false, keep = false, busy = false, audio = false, muted = false,
        safeGET = false, pending = false
    var inactive = Date(), zoom = 1.0
    init(_ id: Int, _ url: String) {
        self.id = id
        self.url = url
    }
    var dict: Object {
        [
            "id": id, "url": url, "title": title, "busy": busy, "audio": audio, "muted": muted, "asleep": asleep,
            "parked": parked, "keep": keep,
        ]
    }
    func detach() {
        observations.removeAll()
        view?.navigationDelegate = nil
        view?.uiDelegate = nil
        view?.stopLoading()
        view?.removeFromSuperview()
        view = nil
        filtered = false
    }
}

extension Browser: WKNavigationDelegate, WKUIDelegate {
    func sync() {
        guard ready, !queued else { return }
        queued = true
        DispatchQueue.main.async { if self.queued { self.syncNow() } }
    }
    func syncNow() {
        guard ready, let selected else { return }
        queued = false
        window.title = selected.title.isEmpty ? "Клевер" : selected.title + " — Клевер"
        send([
            "tabs": tabs.map { $0.dict }, "id": selected.id, "back": selected.view?.canGoBack ?? false,
            "forward": selected.view?.canGoForward ?? false, "zoom": selected.zoom, "reopen": !closed.isEmpty,
            "focusNew": focusNew,
        ])
        focusNew = false
    }
    @discardableResult func appendTab(_ url: String) -> Tab {
        counter += 1
        let t = Tab(counter, url)
        tabs.append(t)
        return t
    }
    func newTab(_ s: String = "", background: Bool = false) {
        let t = appendTab(s)
        if background {
            sync()
            dirty()
        } else {
            select(t)
            focusNew = s.isEmpty
        }
    }
    func wake(_ t: Tab) {
        guard let v = t.view else { return }
        if v.superview == nil { root.addSubview(v, positioned: .above, relativeTo: shell) }
        t.asleep = false
        v.isHidden = t !== selected
    }
    func select(_ t: Tab) {
        focusNew = false
        if let old = selected, old !== t {
            if full { window.toggleFullScreen(nil) }
            old.view?.isHidden = true
            old.inactive = Date()
        }
        selected = t
        if let v = t.view {
            wake(t)
            place()
            window.makeFirstResponder(v)
        } else if !t.url.isEmpty {
            if t.parked {
                t.restoreURL = t.url
                t.parked = false
            }
            navigate(t, t.url)
        } else {
            window.makeFirstResponder(shell)
        }
        sync()
        dirty()
    }
    func closeTab(_ t: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        if web(t.url) != nil {
            closed.append(t.url)
            if closed.count > 30 { closed.removeFirst() }
        }
        tabs.remove(at: i)
        t.detach()
        if tabs.isEmpty { newTab() } else if selected === t { select(tabs[min(i, tabs.count - 1)]) }
        sync()
        dirty()
    }
    func reopen() { if let s = closed.popLast() { newTab(s) } }
    func reload() {
        if selected.busy {
            selected.view?.stopLoading()
            selected.pending = false
            selected.busy = false
            sync()
        } else if selected.view?.url != nil {
            selected.view?.reload()
        } else if !selected.url.isEmpty {
            navigate(selected, selected.url)
        }
    }
    func zoom(_ level: Double) {
        selected.zoom = min(4, max(0.25, level))
        selected.view?.pageZoom = selected.zoom
        sync()
    }
    func navigate(_ t: Tab, _ s: String) {
        guard let url = web(s) else {
            toast("Введите адрес сайта с http или https")
            return
        }
        t.url = url.absoluteString
        t.busy = true
        t.safeGET = false
        sync()
        if installing && blocked {
            t.pending = true
            return
        }
        t.pending = false
        let v = t.view ?? makePage(t)
        configureMainPage(t, url)
        v.load(URLRequest(url: url))
        if selected === t { window.makeFirstResponder(v) }
    }
    // Google Search serves a text-only conversion card to the bare WKWebView
    // user agent even when all content rules are off. Keep the WebKit platform
    // and engine tokens and advertise desktop compatibility only on Search.
    static func desktopSearchAgent(_ base: String) -> String? {
        guard !base.contains("Safari/"),
            let token = base.split(separator: " ").first(where: { $0.hasPrefix("AppleWebKit/") }),
            let engine = token.split(separator: "/").last, engine.first?.isNumber == true
        else { return nil }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return base + " Version/\(version.majorVersion).\(version.minorVersion) Safari/\(engine) Klever/1.0"
    }
    static func isDesktopSearch(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
            let host = url.host?.lowercased(),
            ["www.google.com", "google.com", "www.google.kz", "google.kz"].contains(host)
        else { return false }
        return ["", "/", "/search", "/webhp"].contains(url.path)
    }
    func configureMainPage(_ t: Tab, _ url: URL) {
        // Reset on navigation away, including redirects and history traversal.
        // The compatibility choice never adds a site to the shield's exceptions.
        let agent = Self.isDesktopSearch(url) ? searchUserAgent : nil
        // WebKit may expose an unset custom user agent as an empty string.
        if let view = t.view, (view.customUserAgent ?? "") != (agent ?? "") { view.customUserAgent = agent }
        applyShield(t, url)
    }
    func makePage(_ t: Tab) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = siteData
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = true
        config.preferences.inactiveSchedulingPolicy = .suspend
        let v = WKWebView(frame: root.bounds, configuration: config)
        v.allowsBackForwardNavigationGestures = true
        v.navigationDelegate = self
        v.uiDelegate = self
        v.pageZoom = t.zoom
        t.view = v
        wake(t)
        place()
        t.observations = [
            v.observe(\.title, options: [.new]) { [weak self, weak t] view, _ in
                MainActor.assumeIsolated {
                    guard let self, let t, t.view === view else { return }
                    t.title = String((view.title ?? "").prefix(200))
                    self.sync()
                }
            },
            v.observe(\.url, options: [.new]) { [weak self, weak t] view, _ in
                MainActor.assumeIsolated {
                    guard let self, let t, t.view === view, let s = view.url?.absoluteString, web(s) != nil else {
                        return
                    }
                    t.url = s
                    self.dirty()
                    self.sync()
                }
            },
            v.observe(\.isLoading, options: [.new]) { [weak self, weak t] view, _ in
                MainActor.assumeIsolated {
                    guard let self, let t, t.view === view else { return }
                    t.busy = view.isLoading
                    self.sync()
                }
            },
            v.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } },
            v.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } },
        ]
        return v
    }
    func tab(_ v: WKWebView) -> Tab? { tabs.first { $0.view === v } }
    func webView(
        _ v: WKWebView, decidePolicyFor a: WKNavigationAction,
        decisionHandler reply: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let u = a.request.url
        if v === shell {
            reply(u == home && a.targetFrame?.isMainFrame == true ? .allow : .cancel)
            return
        }
        guard let t = tab(v), let url = u else {
            reply(.cancel)
            return
        }
        let valid = web(url.absoluteString) != nil
        if a.shouldPerformDownload && (valid || url.scheme == "blob" || url.scheme == "data") {
            reply(.download)
            return
        }
        if let frame = a.targetFrame, !frame.isMainFrame {
            reply(valid || ["about", "data", "blob"].contains(url.scheme ?? "") ? .allow : .cancel)
            return
        }
        if a.targetFrame == nil || (a.navigationType == .linkActivated && a.modifierFlags.contains(.command)) {
            reply(.cancel)
            if valid && a.navigationType == .linkActivated {
                DispatchQueue.main.async {
                    self.newTab(url.absoluteString, background: a.modifierFlags.contains(.command))
                }
            } else if t === selected {
                toast("Всплывающее окно заблокировано")
            }
            return
        }
        guard valid else {
            reply(.cancel)
            if t === selected { toast("Этот тип ссылки не поддерживается") }
            return
        }
        t.safeGET = a.request.httpMethod == "GET"
        configureMainPage(t, url)
        reply(.allow)
    }
    func webView(
        _ v: WKWebView, decidePolicyFor response: WKNavigationResponse,
        decisionHandler reply: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        guard v !== shell else {
            reply(.allow)
            return
        }
        if response.isForMainFrame, let u = response.response.url, let t = tab(v) { configureMainPage(t, u) }
        let disposition =
            (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        reply(!response.canShowMIMEType || disposition.lowercased().hasPrefix("attachment") ? .download : .allow)
    }
    func webView(_ v: WKWebView, didFinish navigation: WKNavigation!) {
        guard let t = tab(v), let s = v.url?.absoluteString, web(s) != nil else { return }
        t.busy = false
        t.url = s
        t.title = String((v.title ?? "").prefix(200))
        if t.muted { setMuted(t, true) }
        if t.restoreURL == s {
            if t.scroll > 0 { v.evaluateJavaScript("scrollTo(0,\(t.scroll))", completionHandler: nil) }
        } else if settings["remember"] as? Bool != false {
            let item: Object = ["url": s, "title": t.title, "date": now()]
            history.removeAll { $0["url"] as? String == s }
            history.insert(item, at: 0)
            if history.count > 400 { history.removeLast() }
            send(["visit": item])
            dirty()
        }
        t.restoreURL = ""
        t.scroll = 0
        sync()
        favicon(t)
    }
    func failed(_ v: WKWebView, _ error: Error) {
        if v === shell {
            issue(error.localizedDescription)
            return
        }
        guard let t = tab(v) else { return }
        let e = error as NSError
        if test { log("Navigation: " + e.localizedDescription + " " + String(e.code)) }
        if e.code == NSURLErrorCancelled || (e.domain == WKError.errorDomain && e.code == 102) { return }
        t.busy = false
        t.safeGET = false
        // Avoid showing a previous origin's content under the failed destination.
        if let actual = v.url, web(actual.absoluteString) != nil { t.url = actual.absoluteString }
        if selected === t { toast("Страница не открылась. " + error.localizedDescription) }
        sync()
    }
    func webView(_ v: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(v, error)
    }
    func webView(_ v: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(v, error) }
    func webViewWebContentProcessDidTerminate(_ v: WKWebView) {
        if v === shell {
            ready = false
            shell.load(URLRequest(url: home))
            return
        }
        if let t = tab(v) {
            t.busy = false
            t.safeGET = false
            sync()
            toast("Страница остановлена. Обновите вкладку.")
        }
    }

    // Fetch only same-origin icons within the page's own WebKit context.
    func favicon(_ t: Tab) {
        let s = t.url
        t.view?.callAsyncJavaScript(
            """
            const link=document.querySelector('link[rel~="icon"]');
            const u=new URL(link?.href || '/favicon.ico',location.href);
            if (u.origin!==location.origin) return '';
            const im=new Image(); im.src=u.href;
            await im.decode();
            const c=document.createElement('canvas');c.width=c.height=32;
            c.getContext('2d').drawImage(im,0,0,32,32);
            return c.toDataURL('image/png').split(',')[1];
            """, arguments: [:], in: nil, in: .defaultClient
        ) { [weak self, weak t] r in
            guard let self, let t, t.url == s, case .success(let data) = r, let text = data as? String,
                text.count <= 24576
            else { return }
            self.send(["favicon": t.id, "source": s, "image": text])
        }
    }
    func mediaStates() {
        for t in tabs where !t.asleep {
            t.view?.requestMediaPlaybackState { [weak self, weak t] state in
                guard let self, let t else { return }
                let playing = state == .playing
                if t.audio != playing {
                    t.audio = playing
                    self.sync()
                }
            }
        }
    }
    func mute(_ t: Tab) {
        t.muted.toggle()
        setMuted(t, t.muted)
        sync()
    }
    func setMuted(_ t: Tab, _ on: Bool) {
        t.view?.callAsyncJavaScript(
            """
            if (!globalThis.saved) {
              globalThis.saved=new WeakMap();
              globalThis.apply=m=>{
                if (globalThis.silent) {
                  if(!saved.has(m))saved.set(m,m.muted);
                  if(!m.muted)m.muted=true;
                } else if(saved.has(m)) {m.muted=saved.get(m);saved.delete(m)}
              };
              for(const e of ['play','volumechange'])document.addEventListener(e,event=>apply(event.target),true);
            }
            globalThis.silent=on;
            document.querySelectorAll('audio,video').forEach(apply);
            """, arguments: ["on": on], in: nil, in: .defaultClient, completionHandler: nil)
    }
    func webView(
        _ v: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
        completionHandler reply: @escaping ([URL]?) -> Void
    ) {
        guard v === selected.view else {
            reply(nil)
            return
        }
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = p.allowsMultipleSelection
        picker.canChooseDirectories = p.allowsDirectories
        picker.beginSheetModal(for: window) { r in reply(r == .OK ? picker.urls : nil) }
    }
    func dialog(
        _ v: WKWebView, _ frame: WKFrameInfo, _ text: String, confirm: Bool = false, field: NSTextField? = nil
    ) -> Bool {
        guard v === selected.view else { return false }
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = String(text.prefix(1500))
        alert.addButton(withTitle: "OK")
        if confirm { alert.addButton(withTitle: "Отмена") }
        if let field {
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
        }
        return alert.runModal() == .alertFirstButtonReturn
    }
    func webView(
        _ v: WKWebView, runJavaScriptAlertPanelWithMessage text: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler reply: @escaping () -> Void
    ) {
        _ = dialog(v, frame, text)
        reply()
    }
    func webView(
        _ v: WKWebView, runJavaScriptConfirmPanelWithMessage text: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler reply: @escaping (Bool) -> Void
    ) {
        reply(dialog(v, frame, text, confirm: true))
    }
    func webView(
        _ v: WKWebView, runJavaScriptTextInputPanelWithPrompt text: String, defaultText: String?,
        initiatedByFrame frame: WKFrameInfo, completionHandler reply: @escaping (String?) -> Void
    ) {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = defaultText ?? ""
        reply(dialog(v, frame, text, confirm: true, field: field) ? field.stringValue : nil)
    }
}
