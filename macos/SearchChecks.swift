import WebKit

extension Browser {
    func checkSearchPolicy() throws {
        let search = URL(string: "https://www.google.com/search?q=EUR+KZT")!
        let local = URL(string: "https://www.google.kz/")!
        let outside = ["http://www.google.com/search", "https://www.google.com:8443/search",
                       "https://www.google.com.example.org/search", "https://accounts.google.com/",
                       "https://www.google.com/ads", "https://example.org/search"]
        try check(Self.isDesktopSearch(search) && Self.isDesktopSearch(local)
            && outside.allSatisfy { !Self.isDesktopSearch(URL(string: $0)!) },
            "Desktop compatibility limited to Google Search")
        let t = selected!
        let v = makePage(t)
        defer { t.detach() }
        let original = v.customUserAgent ?? ""
        configureMainPage(t, search)
        try check(v.customUserAgent?.contains("Safari/") == true && t.filtered && exceptions.isEmpty,
                  "Desktop search keeps all shield lists enabled")
        configureMainPage(t, URL(string: "https://example.org/")!)
        try check((v.customUserAgent ?? "") == original && t.filtered, "Restore the default user agent on leaving search")
    }

    // Explicit opt-in only. Don't make the normal suite depend on a third-party
    // card, its locale, network availability or the amount of today's quote.
    func checkGoogleCard() async throws {
        let address = try await js("return urlOf('евро в тенге')") as? String
        guard let address, let url = web(address), Self.isDesktopSearch(url) else {
            throw CheckFailure(label: "Google search URL unavailable")
        }
        for enabled in [true, false] {
            if blocked != enabled { configureShield("global") }
            navigate(selected, address)
            guard let v = selected.view else { throw CheckFailure(label: "No search page") }
            var ready = false
            for _ in 0..<80 {
                await delay(200)
                guard let current = v.url, Self.isDesktopSearch(current) else { continue }
                if (try? await js("""
                    const visible = q => [...document.querySelectorAll(q)].filter(e => e.offsetWidth && e.offsetHeight);
                    const f = visible('input[type=number]');
                    const currencies = visible('select').map(e => e.selectedOptions[0]?.textContent).join(' ');
                    return document.readyState === 'complete' && f.length >= 2 &&
                        f[0].valueAsNumber === 1 && f[1].valueAsNumber > 0 &&
                        /евро|euro|EUR/i.test(currencies) && /тенге|tenge|KZT/i.test(currencies);
                    """, v) as? Bool) == true { ready = true; break }
            }
            let state = enabled ? "on" : "off"
            try check(ready && selected.filtered == enabled && exceptions.isEmpty,
                      "Google EUR/KZT fields and selectors, shield " + state)
            // The card HTML can arrive before Google's input handlers.
            await delay(1100)
            try await expect(
                "Google EUR/KZT live recalculation, shield " + state,
                """
                const [a,b] = [...document.querySelectorAll('input[type=number]')].filter(e=>e.offsetWidth);
                const rate = b.valueAsNumber;
                a.focus();
                a.value='2';
                a.dispatchEvent(new InputEvent('input',{bubbles:true, data:'2', inputType:'insertText'}));
                a.dispatchEvent(new KeyboardEvent('keyup',{bubbles:true,key:'2',code:'Digit2'}));
                a.dispatchEvent(new Event('change',{bubbles:true}));
                for (let n=0; n<30; n++) {
                    if (Math.abs(b.valueAsNumber - 2*rate) < 0.03) return true;
                    await new Promise(r => setTimeout(r,100));
                }
                return false;
                """, v)
        }
        // Verify what a real subsequent page sees in this very same view.
        navigate(selected, "https://example.com/")
        try await wait("leaving Google Search") {
            self.selected.view?.url?.host == "example.com" && !self.selected.busy && self.selected.title.contains("Example")
        }
        let baseline = try await js("return navigator.userAgent") as? String
        let actual = try await js("return navigator.userAgent", selected.view) as? String
        try check(baseline != nil && actual == baseline, "Website after search sees the original user agent")
    }
}
