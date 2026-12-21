import AppKit
import WebKit

extension Browser: WKDownloadDelegate {
    func webView(_ v: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }
    func webView(_ v: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }
    func entry(_ id: String) -> Int? { transfers.firstIndex { $0["id"] as? String == id } }
    func identifier(_ op: WKDownload) -> String? { operations.first { $0.value === op }?.key }
    func publishTransfers() {
        for (id, op) in operations {
            guard let i = entry(id) else { continue }
            transfers[i]["bytes"] = max(0, op.progress.completedUnitCount)
            transfers[i]["total"] = op.progress.totalUnitCount
        }
        let publicRows = transfers.map { row -> Object in
            var copy = row
            copy.removeValue(forKey: "path")
            return copy
        }
        send(["transfers": publicRows])
        if operations.isEmpty {
            downloadTimer?.invalidate()
            downloadTimer = nil
        } else if downloadTimer == nil {
            downloadTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.publishTransfers() }
            }
        }
    }
    func download(
        _ op: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
        completionHandler reply: @escaping (URL?) -> Void
    ) {
        let folder = test ? profile : files.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let base = (suggestedFilename as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        let name = base.hasPrefix(".") || base.isEmpty || base == "/" ? "Klever-download" : base
        let parts = name as NSString
        var url = folder.appendingPathComponent(name)
        var index = 1
        while files.fileExists(atPath: url.path)
            || transfers.contains(where: {
                $0["path"] as? String == url.path && $0["status"] as? String == "active"
            })
        {
            let suffix = parts.pathExtension.isEmpty ? "" : "." + parts.pathExtension
            url = folder.appendingPathComponent(parts.deletingPathExtension + " (\(index))" + suffix)
            index += 1
        }
        let id = identifier(op) ?? UUID().uuidString
        if let i = entry(id) { transfers.remove(at: i) }
        operations[id] = op
        transfers.insert(
            [
                "id": id, "path": url.path, "name": url.lastPathComponent, "site": response.url?.host ?? "",
                "date": now(), "bytes": 0, "total": response.expectedContentLength, "status": "active",
            ], at: 0)
        reply(url)
        publishTransfers()
        dirty()
        toast("Загрузка · " + url.lastPathComponent + "   ⌘J")
    }
    func finish(_ id: String, _ status: String, _ resumeData: Data? = nil) {
        guard let i = entry(id) else { return }
        if let op = operations[id] { transfers[i]["bytes"] = max(0, op.progress.completedUnitCount) }
        transfers[i]["status"] = status
        operations[id] = nil
        resumes[id] = resumeData
        while transfers.count > 150,
            let last = transfers.lastIndex(where: {
                !["active", "paused"].contains($0["status"] as? String ?? "")
            })
        { transfers.remove(at: last) }
        publishTransfers()
        dirty()
    }
    func downloadDidFinish(_ op: WKDownload) {
        if let id = identifier(op) { finish(id, "done") }
    }
    func download(_ op: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let id = identifier(op) {
            finish(id, resumeData == nil ? "stopped" : "paused", resumeData)
            toast(error.localizedDescription)
        }
    }
    func transfer(_ arg: Object) {
        let action = arg["action"] as? String
        if action == "clear" {
            transfers.removeAll { !["active", "paused"].contains($0["status"] as? String ?? "") }
            publishTransfers()
            dirty()
            return
        }
        guard let id = arg["id"] as? String, let i = entry(id) else { return }
        let item = transfers[i]
        if let op = operations[id] {
            if action == "cancel" {
                op.cancel { _ in }
                finish(id, "canceled")
            }
            if action == "pause" {
                if op.progress.isPausable {
                    op.progress.pause()
                    transfers[i]["status"] = "paused"
                } else {
                    toast("Источник не поддерживает паузу. Загрузка продолжается.")
                }
            }
            if action == "resume" {
                op.progress.resume()
                transfers[i]["status"] = "active"
            }
        } else if let data = resumes[id] {
            if action == "cancel" { finish(id, "canceled") }
            if action == "resume" {
                resumes[id] = nil
                transfers[i]["status"] = "active"
                let owner = selected.view ?? makeDownloadView()
                owner.resumeDownload(fromResumeData: data) { [owner] op in
                    _ = owner
                    self.operations[id] = op
                    op.delegate = self
                    self.publishTransfers()
                }
            }
        } else if action == "remove" {
            transfers.remove(at: i)
        } else if action == "folder", item["status"] as? String == "done", let path = item["path"] as? String {
            if files.fileExists(atPath: path) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } else {
                toast("Файл перемещён или удалён")
            }
        }
        publishTransfers()
        dirty()
    }
    func makeDownloadView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = siteData
        return WKWebView(frame: .zero, configuration: config)
    }
}
