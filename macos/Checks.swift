import AppKit
import WebKit

struct CheckFailure: LocalizedError {
    let label: String
    var errorDescription: String? { label }
}
extension Browser {
    func log(_ line: String) {
        results.append(line)
        try? (results.joined(separator: "\n") + "\n").write(
            to: reportFolder.appendingPathComponent("smoke.log"), atomically: true, encoding: .utf8)
    }
    func complete(_ status: String) {
        log(status)
        try? files.removeItem(at: profile)
        exit(status == "PASS" ? 0 : 1)
    }
    func startChecks() {
        guard test, ready, !installing, !testingStarted else { return }
        testingStarted = true
        Task {
            await delay(2100)
            log("Test window: render while occluded")
            if !painted {
                NSApp.unhide(nil)
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
                await delay(2600)
            }
            do {
                try check(painted && cover == nil, "Launch and splash dismissal")
                log("UI mounted: \(painted)")
                try check(filters.count == 8 && shieldError.isEmpty, "WebKit content lists")
                if mode == "--google-check" {
                    try await checkGoogleCard()
                    try check(issues.isEmpty, "No script or bridge errors")
                    complete("PASS")
                    return
                }
                if mode == "--all" || mode == "--smoke" {
                    try checkSearchPolicy()
                    try await checkUI()
                }
                if mode == "--all" || mode == "--frames" {
                    if try await js("return document.hidden") as? Bool == true {
                        issue("Frames unavailable while window is hidden")
                    } else {
                        try await frames()
                    }
                }
                if mode != "--startup-check" && mode != "--frames" {
                    let server = try Fixture()
                    defer { withExtendedLifetime(server) {} }
                    try await wait("local test server") { server.origin != nil }
                    guard let origin = server.origin else { throw CheckFailure(label: "HTTP fixture unavailable") }
                    if mode != "--bench" { try await checkPages(origin) }
                    if mode != "--smoke" { try await benchmark(origin) }
                }
                try check(issues.isEmpty, "No script or bridge errors")
                complete("PASS")
            } catch {
                log(String(describing: error))
                if let context = try? await js(
                    "return [document.hidden,document.readyState,document.body.className,panel,section,String(p.game),document.querySelector('#clock')?.innerText].join(' | ')"
                ) {
                    log("UI: " + String(describing: context))
                }
                complete("FAIL · " + error.localizedDescription)
            }
        }
    }
    func delay(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    func check(_ ok: Bool, _ name: String) throws {
        guard ok else { throw CheckFailure(label: name) }
        log("OK · " + name)
    }
    func wait(_ name: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<120 {
            if predicate() { return }
            await delay(65)
        }
        throw CheckFailure(label: "Timeout · " + name)
    }
    @discardableResult func js(_ body: String, _ v: WKWebView? = nil) async throws -> Any {
        try await withCheckedThrowingContinuation { continuation in
            (v ?? shell).callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .success(let x): continuation.resume(returning: x)
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }
    func expect(_ name: String, _ code: String, _ v: WKWebView? = nil) async throws {
        try check(try await js(code, v) as? Bool == true, name)
    }
    func preview(_ name: String) async throws {
        let folder = reportFolder.appendingPathComponent("preview")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = try await shell.takeSnapshot(configuration: nil)
        guard let raw = image.tiffRepresentation,
            let data = NSBitmapImageRep(data: raw)?.representation(
                using: .jpeg, properties: [.compressionFactor: 0.85])
        else { throw CheckFailure(label: "Snapshot " + name) }
        try data.write(to: folder.appendingPathComponent(name + ".jpg"))
    }
    func checkUI() async throws {
        try await expect(
            "Home, title, Manrope and clock",
            "await document.fonts.ready;return !!$('#clock time') && Array.from(document.fonts).some(f=>f.family==='Manrope' && f.status==='loaded') && getComputedStyle($('.tab span')).display!=='none'"
        )
        try await preview("normal")
        greet()
        try check(cover != nil && root.subviews.last === cover, "Replay greeting")
        skip()
        ui("settings")
        await delay(280)
        try await js("$('[data-go=about]').click()")
        await delay(290)
        try await expect(
            "About and third-party notices",
            "return $$('.notice pre').length===3 && content.innerText.includes('WebKit')")
        try await expect(
            "Sidebar: add, edit, remove",
            """
            show('');
            for(const link of ['youtube.com','github.com','vk.com','web.telegram.org','unused.test']){
              $('#pinAdd').click();$('#pinUrl').value=link;$('[data-go=savePin]').click()
            }
            $('#pins button:last-child').dispatchEvent(new MouseEvent('contextmenu',{bubbles:true}));
            $('[data-go=deletePin]').click();
            return $$('#pins button').length===4
            """)
        try await expect(
            "Quick link, URL validation, search engines",
            """
            editTile(-1);$('#tileName').value='Example';$('#tileUrl').value='example.com';action('saveTile');
            const good=p.tiles.at(-1).url==='https://example.com/';editTile(p.tiles.length-1);action('deleteTile');
            return good&&p.tiles.length===5&&Object.keys(engines).every(k=>{p.engine=k;return urlOf('a b')===engines[k]+'a%20b'})&&urlOf('http://name:pass@example.com',true)===''
            """)
        try await expect(
            "Drag handlers for pins and quick links",
            """
            const move=(query,items)=>{
              const [a,b]=$$(query), first=items[0].url;
              const dataTransfer=new DataTransfer();
              a.dispatchEvent(new DragEvent('dragstart',{dataTransfer}));
              b.dispatchEvent(new DragEvent('drop',{dataTransfer}));
              return items[1].url===first;
            }
            return move('#pins button',p.pins)&&move('#shortcuts .tile',p.tiles)
            """)
        try await js("p.engine='Google';$('#addTab').click()")
        try await wait("add tab") { tabs.count == 2 }
        await delay(200)
        try await js("$('.tab.selected').dispatchEvent(new MouseEvent('dblclick',{button:0,bubbles:true}))")
        try await wait("double-click close") { tabs.count == 1 }
        for _ in 0..<16 { newTab() }
        await delay(420)
        try await expect(
            "17 tabs, automatic icon mode",
            "return document.body.classList.contains('iconTabs') && $$('.tab').length===17")
        for t in tabs.dropFirst() { closeTab(t) }
        await delay(320)
        try await expect("Tab labels return", "return !document.body.classList.contains('iconTabs')")
        let first = selected!
        newTab()
        await delay(220)
        try await js(
            """
            const [a,b]=$$('.tab'),dataTransfer=new DataTransfer();
            a.dispatchEvent(new DragEvent('dragstart',{dataTransfer}));
            b.dispatchEvent(new DragEvent('drop',{dataTransfer}));
            a.dispatchEvent(new DragEvent('dragend',{dataTransfer}));
            """)
        try await wait("reorder tabs") { self.tabs.last === first }
        try await js("$('.tab.selected').dispatchEvent(new MouseEvent('auxclick',{bubbles:true,button:1}))")
        try await wait("middle button") { self.tabs.count == 1 }
        try check(selected === first, "Tab reordering and middle button close")
        try await checkKeys()
        await delay(290)
        try await js("$('#themeBtn').click()")
        await delay(300)
        try await expect(
            "All seven wallpapers and palettes",
            """
            for(const [i,item] of themes.entries()){
              $$('button[data-theme]')[i].click();await artReady;
              if($('#wall img')?.getAttribute('src')!==item[1]+'.jpg'||$('#wall img').naturalWidth<100||p.theme!==i)return false;
            }
            return themes.length===7 && $('#content').scrollWidth<=$('#content').clientWidth+1
            """)
        try await expect(
            "Game mode, 12 shapes and 11 outline targets",
            """
            $$('button[data-theme]')[3].click();$('[data-mode=game]').click();
            $('[data-section=details]').click();
            for(const key of Object.keys(forms)){
              const b=document.querySelector('[data-form=tabForm][data-variant='+key+']');if(!b)return false;b.click();
              if(p.tabForm!==key)return false;
            }
            $('[data-section=edges]').click();$('[data-paint=flow]').click();
            return p.game && Object.keys(forms).length===12 && Object.keys(groups).length===11 && edgeFor('tab').type==='flow'
            """)
        await delay(500)
        try await preview("game")
        try await expect(
            "Mode isolation and return",
            "switchMode(false);const clean=!$('.tab .stroke');switchMode(true);return clean && $('.tab.selected .stroke')?.dataset.paint==='flow'"
        )
        try await expect(
            "Six clocks, seconds, 12-hour clock",
            """
            $('[data-section=clock]').click();
            for(const face of Object.keys(clockNames)){
              document.querySelector('[data-clocktype='+face+']').click();if(!document.querySelector('#clock .watch.'+face))return false
            }
            $('[data-clocktype=glass]').click();
            $('[data-key=seconds]').click();$('[data-key=hour12]').click();
            return Object.keys(clockNames).length===6 && !!$('#clock time em') && !!$('#clock time sup')
            """)
        try await checkAppearance()
        try await expect(
            "Calendar and memo",
            """
            $('[data-widget=week]').click();const week=$$('#clock .week > div').length===7;
            $('[data-widget=memo]').click();const n=$('[data-key=note]');n.value='Клевер';n.dispatchEvent(new Event('input',{bubbles:true}));
            return week && p.note==='Клевер' && n.maxLength===120 && $('#clock .memo').textContent.includes('Клевер')
            """)
        try await js("$('[data-widget=focus]').click();$('[data-focus=toggle]').click()")
        await delay(1230)
        try await expect(
            "Focus timer, pause and reset",
            "focusAction('toggle');const paused=secondsLeft()<1500&&!end;focusAction('reset');return paused&&secondsLeft()===1500"
        )
        try await expect(
            "Wallpaper independent from palette, eco mode",
            """
            $('[data-widget=time]').click();$('[data-section=walls]').click();
            $('[data-key=linkPalette]').click();$('[data-scene=coast]').click();await artReady;
            const ok=p.theme===3&&$('#wall img').getAttribute('src')==='coast.jpg';
            $('[data-section=details]').click();$('[data-key=eco]').click();
            const eco=document.body.classList.contains('eco')&&!$('.stroke[data-paint=flow]');
            $('[data-key=eco]').click();show('');return ok&&eco
            """)
        importImage(resources.appendingPathComponent("bay.jpg"))
        await delay(430)
        try await expect(
            "Personal photo",
            "await artReady;return wallpaper && p.scene==='photo' && $('#wall img').naturalWidth>0")
        try await js("send('resetWallpaper');p.restore=true;save()")
        try await wait("wallpaper removal") { !files.fileExists(atPath: wallpaper.path) }
        try await js("switchMode(false);show('menu')")
        await delay(330)
        try await preview("menu")
        let original = window.frame
        window.setContentSize(NSSize(width: 840, height: 580))
        await delay(400)
        try await expect(
            "Small window: no horizontal panel overflow",
            "return $('#content').scrollWidth<=$('#content').clientWidth+1")
        window.setFrame(original, display: true)
        try await js("show('')")
        await delay(300)
    }
    func frames() async throws {
        log("Sampling contours")
        try await js(
            "show('');switchMode(true);target='all';changeEdge('seconds',1.6);changeEdge('play','always');changeEdge('type','flow')"
        )
        await delay(600)
        let result =
            try await js(
                """
                const line=document.querySelector('#addressForm .stroke em');
                if(!line)return {moving:false,reason:'no animated layer'};
                const pos=()=>getComputedStyle(line).transform;
                const start=pos(),t0=performance.now();let prev=t0,deltas=[],late=new Set();
                await new Promise(resolve=>{function tick(t){
                  deltas.push(t-prev);prev=t;if(t-t0>2500)late.add(pos());
                  if(t-t0<3600)requestAnimationFrame(tick);else resolve()
                }requestAnimationFrame(tick)});
                deltas.sort((a,b)=>a-b);
                return {moving:late.size>2 && start!==pos(),frames:deltas.length,ms:prev-t0,p95:deltas[Math.floor(deltas.length*.95)],longFrames:deltas.filter(x=>x>20).length,positionsAfterLoop:late.size};
                """) as? Object ?? [:]
        try json(result, "frames.json")
        try check(result["moving"] as? Bool == true, "Moving stroke after two cycles")
        try await js("switchMode(false);show('')")
    }
    func json(_ value: Any, _ name: String) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(
            to: reportFolder.appendingPathComponent(name))
    }
}
extension Browser {
    func page(_ url: String, new: Bool = true) async throws -> Tab {
        if new { newTab(url) } else { navigate(selected, url) }
        let t = selected!
        try await wait("load " + url) { !t.busy && t.title == "Test page" && t.view?.url?.absoluteString == url }
        await delay(90)
        return t
    }
    func checkPages(_ origin: String) async throws {
        log("WebKit integration")
        try await js("$('#search').value='example.com';$('#searchForm').requestSubmit()")
        try await wait("example.com") {
            !self.selected.busy && self.selected.title.contains("Example")
                && self.history.contains { $0["url"] as? String == "https://example.com/" }
        }
        try check(
            selected.view?.frame.minX == 56 && selected.view?.frame.maxY == root.bounds.maxY - CGFloat(dims[1]),
            "HTTPS, title, history, content placement")
        try await expect(
            "Web pages cannot access the shell bridge", "return !window.webkit?.messageHandlers?.klever",
            selected.view)
        ui("sidebar")
        try await wait("hide sidebar") { self.selected.view?.frame.minX == 0 }
        ui("sidebar")
        try await wait("show sidebar") { self.selected.view?.frame.minX == 56 }
        ui("bookmark")
        await delay(350)
        save()
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: dataFile)) as? Object
        let options = saved?["options"] as? Object
        try check(
            (options?["bookmarks"] as? [Object])?.count == 1 && (options?["pins"] as? [Object])?.count == 4
                && (saved?["session"] as? [String])?.first == "https://example.com/"
                && options?["note"] as? String == "Клевер" && options?["outlines"] as? Object != nil,
            "On-disk session, bookmark, pins, note and design")
        let restored = Browser()
        restored.load(saved ?? [:])
        try check(
            restored.tabs.count == tabs.count && restored.selected?.url == selected.url
                && restored.history.count == 1, "Restoring profile into a fresh browser model")
        closeTab(selected)
        reopen()
        try await wait("reopen") { !self.selected.busy && self.selected.title.contains("Example") }
        zoom(1.3)
        try check(selected.view?.pageZoom == 1.3, "Reopen and zoom")
        zoom(1)
        newTab()
        await delay(260)
        ui("bookmarks")
        await delay(360)
        try await expect(
            "Bookmark icons and pin from bookmark",
            """
            const list=$$('.markGrid [data-entry]');if(list.length!==1)return false;
            list[0].dispatchEvent(new MouseEvent('contextmenu',{bubbles:true}));$('[data-pinmark]').click();
            return $$('#pins button').length===5
            """)
        ui("history")
        await delay(380)
        try await js(
            "$('#filter').value='example';$('#filter').dispatchEvent(new Event('input'));$('[data-forget]').click()"
        )
        try await wait("history removal") { self.history.isEmpty }
        try await js("show('')")
        await delay(300)
        let fixture = try await page(origin + "/page", new: false)
        let probe = """
            const ok=async u=>{try{return await (await fetch(u)).text()==='ok'}catch{return false}};
            return [getComputedStyle(document.querySelector('.ad-banner')).display==='none',await ok('/ads/ads.js'),await ok('/normal.txt')].join(',');
            """
        for (cmd, want) in [
            ("", "true,false,true"), ("site", "false,true,true"), ("reset", "true,false,true"),
            ("global", "false,true,true"), ("global", "true,false,true"),
        ] {
            if !cmd.isEmpty {
                configureShield(cmd)
                fixture.view?.reload()
                await delay(450)
            }
            try await wait("test reload") { !fixture.busy }
            let observed = try await js(probe, fixture.view) as? String ?? ""
            try check(
                observed == want,
                "Shield " + (cmd.isEmpty ? "default" : cmd) + " · " + observed + " expected " + want)
        }
        try await js("const v=document.createElement('video');document.body.appendChild(v)", fixture.view)
        mute(fixture)
        await delay(100)
        try await expect("Mute a video element", "return document.querySelector('video').muted", fixture.view)
        mute(fixture)
        await delay(100)
        try await expect(
            "Restore original volume state", "return !document.querySelector('video').muted", fixture.view)
        try check(
            web("file:///etc/hosts") == nil && web("https://user:pass@example.com") == nil
                && web("javascript:void(0)") == nil && web("http://localhost:3000") != nil,
            "URL scheme and credential restrictions")
        try await js("window.open('/page-popup');", fixture.view)
        await delay(200)
        try check(selected === fixture, "Unrequested popup blocked")
        try await js(
            "const a=document.createElement('a');a.href=URL.createObjectURL(new Blob(['Klever']));a.download='Klever.txt';a.click()",
            fixture.view)
        try await wait("Blob download") { self.transfers.first?["status"] as? String == "done" }
        guard let path = transfers.first?["path"] as? String else { throw CheckFailure(label: "Download path") }
        try check(try String(contentsOfFile: path, encoding: .utf8) == "Klever", "Blob download contents")
        ui("downloads")
        await delay(360)
        try await preview("downloads")
        try await js("$('[data-file=remove]').click();show('')")
        try await wait("remove download") { self.transfers.isEmpty }
        try check(files.fileExists(atPath: path), "Removing record leaves file intact")
        try await js("document.querySelector('a').click()", fixture.view)
        try await wait("HTTP download") { self.transfers.first?["status"] as? String == "done" }
        try check(
            transfers.first?["path"] as? String != path && files.fileExists(atPath: path),
            "HTTP attachment, no overwrite")
        let original = fixture.url
        let next = origin + "/page-next"
        let countBefore = history.count
        settings["remember"] = false
        _ = try await page(next, new: false)
        try check(
            fixture.view?.canGoBack == true && history.count == countBefore,
            "Disable history, keep page navigation")
        run("back")
        try await wait("go back") {
            fixture.url == original && !fixture.busy && fixture.view?.canGoForward == true
        }
        run("forward")
        try await wait("go forward") { fixture.url == next && !fixture.busy }
        settings["remember"] = true
        log("OK · Forward and back")
        let prior = tabs.count
        let form = try await page(origin + "/page-form")
        try await js("document.querySelector('#field').value='draft'", form.view)
        let article = try await page(origin + "/page-scroll")
        try await js("scrollTo(0,480)", article.view)
        let kept = try await page(origin + "/page-keep")
        kept.keep = true
        newTab()
        let back = Date(timeIntervalSinceNow: -6 * 60)
        settings["limit"] = 0
        article.inactive = back
        await sweep()
        try check(article.asleep && article.view?.superview == nil, "Detached sleeping page")
        select(article)
        await delay(270)
        try check(!article.asleep && article.view?.superview === root, "Wake on select")
        newTab()
        settings["limit"] = 4
        for t in [form, article, kept, fixture] { t.inactive = Date(timeIntervalSinceNow: -16 * 60) }
        await sweep()
        try check(
            article.parked && article.view == nil && form.view != nil && kept.view != nil && !kept.asleep,
            "Eviction with protected draft and pinned tab")
        try check(fixture.view != nil && !fixture.parked, "Protect back/forward history from eviction")
        select(article)
        try await wait("restored scroll") { !article.busy && article.view?.url != nil }
        await delay(450)
        try await expect("Restored scroll", "return scrollY===480", article.view)
        select(form)
        await delay(210)
        try await expect(
            "Draft still present", "return document.querySelector('#field').value==='draft'", form.view)
        try check(tabs.count == prior + 5, "No extra tabs from downloads")
        try await js("send('clearData')")
        try await wait("clear data") { self.history.isEmpty }
        try check((settings["bookmarks"] as? [Object])?.count == 1, "Clearing site data preserves bookmarks")
        for t in Array(tabs) { closeTab(t) }
        await delay(250)
    }
    func benchmark(_ origin: String) async throws {
        log("Measuring application process; WebKit helper processes excluded")
        var rows = [Object]()
        func record(_ name: String) async {
            await delay(600)
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(
                MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
                }
            }
            let live = tabs.filter { $0.view != nil }.count
            rows.append([
                "stage": name, "tabs": tabs.count, "views": live,
                "appRSSBytes": status == KERN_SUCCESS ? info.resident_size : 0,
            ])
            log("Bench · " + name + " · views=\(live) · app RSS=\(info.resident_size)")
        }
        await record("home")
        for i in 0..<12 {
            _ = try await page(origin + "/page-" + String(i), new: i > 0)
            if i == 0 { await record("one") }
        }
        await record("twelve")
        for age in [6, 16] {
            for t in tabs where t !== selected { t.inactive = Date(timeIntervalSinceNow: -Double(age * 60)) }
            await sweep()
            await record("aged\(age)")
        }
        try json(rows, "bench.json")
        try check(
            rows.compactMap { $0["views"] as? Int } == [0, 1, 12, 4, 1], "12-tab memory limit and timed eviction")
    }
}

extension Browser {
    func checkKeys() async throws {
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
            guard
                let e = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "",
                    charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
            else { return false }
            return key(e)
        }
        let first = selected!
        try check(
            press(17) && tabs.count == 2 && press(18) && selected === first && press(25) && selected !== first,
            "Command T, 1 and 9")
        try check(
            press(48, .control) && selected === first && press(48, [.control, .shift]) && selected !== first
                && press(13) && tabs.count == 1, "Control Tab, Control Shift Tab, Command W")
        _ = press(5, [.command, .shift])
        await delay(250)
        try await expect("Command Shift G", "return p.game")
        _ = press(5, [.control, .shift])
        await delay(260)
        try await expect("Control Shift G", "return !p.game")
        for (code, flags, name) in [
            (UInt16(4), NSEvent.ModifierFlags.control, "history"), (16, .command, "history"),
            (38, .command, "downloads"), (43, .command, "settings"), (31, [.command, .shift], "bookmarks"),
        ] {
            _ = press(code, flags)
            await delay(180)
            try await expect("Key handler · " + name, "return panel==='\(name)'")
            try await js("show('')")
            await delay(220)
        }
    }
}
