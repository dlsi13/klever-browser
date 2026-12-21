import AppKit
import WebKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let browser = Browser()
    app.setActivationPolicy(.regular)
    app.delegate = browser
    withExtendedLifetime(browser) { app.run() }
}
