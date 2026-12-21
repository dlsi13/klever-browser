import Foundation
import WebKit

extension Browser {
    func shieldState() {
        let stats: Object = [
            "domains": filterInfo["domains"] as? Int ?? 0, "rules": filterInfo["rules"] as? Int ?? 0,
        ]
        let state: Object = [
            "enabled": blocked, "exceptions": exceptions, "error": shieldError, "installing": installing,
            "listInfo": stats,
        ]
        send(["shield": state])
    }
    func installFilters() async {
        installing = true
        shieldError = ""
        shieldState()
        do {
            let path = profile.appendingPathComponent("Rules")
            try files.createDirectory(at: path, withIntermediateDirectories: true)
            guard let store = WKContentRuleListStore(url: path),
                let rows = filterInfo["lists"] as? [[String: String]], !rows.isEmpty
            else { throw CocoaError(.fileReadCorruptFile) }
            var loaded = [WKContentRuleList]()
            for row in rows {
                guard let id = row["key"], let name = row["name"] else { throw CocoaError(.fileReadCorruptFile) }
                if let list = try? await store.contentRuleList(forIdentifier: id) {
                    loaded.append(list)
                } else {
                    let source = asset(name + ".json")
                    guard
                        let compiled = try await store.compileContentRuleList(
                            forIdentifier: id, encodedContentRuleList: source)
                    else { throw CocoaError(.fileReadCorruptFile) }
                    loaded.append(compiled)
                }
            }
            filters = loaded
        } catch {
            shieldError = "Фильтры не загрузились. " + error.localizedDescription
            toast(shieldError)
        }
        installing = false
        shieldState()
        if test { log("Filters: \(filters.count) \(shieldError)") }
        for t in tabs {
            if t.pending { navigate(t, t.url) } else if let u = web(t.url) { applyShield(t, u) }
        }
        startChecks()
    }
    func exception(_ host: String) -> String? { exceptions.first { host == $0 || host.hasSuffix("." + $0) } }
    func applyShield(_ t: Tab, _ u: URL) {
        guard let c = t.view?.configuration.userContentController else { return }
        let enable = blocked && exception(u.host?.lowercased() ?? "") == nil && !filters.isEmpty
        if t.filtered == enable { return }
        c.removeAllContentRuleLists()
        if enable { for list in filters { c.add(list) } }
        t.filtered = enable
    }
    func configureShield(_ key: String) {
        guard !installing else { return }
        switch key {
        case "global": blocked.toggle()
        case "site":
            guard let host = web(selected.url)?.host?.lowercased(), !host.contains(":"),
                !host.allSatisfy({ $0.isNumber || $0 == "." })
            else { return }
            if let match = exception(host) {
                exceptions.removeAll { $0 == match }
            } else {
                exceptions.append(host)
            }
        case "reset": exceptions = []
        case "retry":
            Task { await installFilters() }
            return
        default: return
        }
        for t in tabs { if let u = web(t.url) { applyShield(t, u) } }
        dirty()
        shieldState()
        toast("Настройки применены. Обновите страницу.")
    }
}
