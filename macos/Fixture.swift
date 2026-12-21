// Test-only ephemeral origin. No files, cookies, or user input are served.
import Foundation
import Network

final class Fixture {
    private let listener: NWListener
    init() throws {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        listener = try NWListener(using: params, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                guard let data else {
                    connection.cancel()
                    return
                }
                let path = String(decoding: data, as: UTF8.self).split(separator: " ").dropFirst().first ?? ""
                let file = path == "/file"
                let document = path.hasPrefix("/page")
                let type = file ? "application/octet-stream" : document ? "text/html" : "text/plain"
                let extra = file ? "Content-Disposition: attachment; filename=Klever.txt\r\n" : ""
                let body =
                    file
                    ? "Klever"
                    : document
                        ? """
                        <!doctype html><meta charset="utf-8"><title>Test page</title>
                        <body style="height:4500px"><h1>Klever · WebKit</h1>
                        <div class="ad-banner">Ad</div><div id="plain">Content</div>
                        <a href="/file" download>Download</a><input id="field" value="">
                        """ : "ok"
                let response =
                    "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nCache-Control: no-store\r\n\(extra)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                    + body
                connection.send(
                    content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .main)
    }
    var origin: String? {
        listener.port.flatMap { $0.rawValue == 0 ? nil : "http://localhost:" + String($0.rawValue) }
    }
    deinit { listener.cancel() }
}
