//  LocalHTTPServer.swift - loopback HTTP server for the front-end bundle.
//  SLIM-CHANGES: Electron loaded the UI from file:// with nodeIntegration,
//  which let the bundle issue synchronous XHR/fetch-free file access. A
//  WKWebView cannot read arbitrary files from a file:// page, so we serve
//  the same bundle (and every file-system request) over 127.0.0.1 instead.
//  Origin is stable, so localStorage, sync XHR and canvas export all behave
//  exactly as they did under Electron.
//
//  Routes:
//    GET  /dist/<path>  -> static file from Resources/web/dist
//    GET  /             -> /dist/index.html
//    POST /api          -> {"op":..., "args":{...}} handled by BridgeRouter
//                          (synchronous operations only: fs / exec)
//
//  Copyright (c) 2026 SlimNaotu contributors.
//  Original DesktopNaotu (c) Jack / NaoTu team, GPL-2.0.

import Foundation
import Network

final class LocalHTTPServer {

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "org.naotu.slim.http", qos: .userInitiated)
    private(set) var port: Int = 0

    /// Root of the bundled front-end (Resources/web).
    var webRoot: URL!
    /// Synchronous bridge entry point. Returns (httpStatus, body).
    var apiHandler: ((String, [String: Any]) -> (Int, String))?

    func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback),
                                                          port: .any)

        let listener = try NWListener(using: params)
        self.listener = listener

        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if let p = listener.port?.rawValue { self.port = Int(p) }
                ready.signal()
            case .failed(let err):
                SlimLog.error("http listener failed: \(err)")
                ready.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            self?.accept(conn)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)

        guard port != 0 else {
            throw NSError(domain: "SlimNaotu", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法监听本地端口"])
        }
        SlimLog.info("http server on 127.0.0.1:\(port)")
    }

    // MARK: - Connections

    private func accept(_ conn: NWConnection) {
        conn.stateUpdateHandler = { state in
            if case .failed = state { conn.cancel() }
        }
        conn.start(queue: queue)
        readRequest(conn, buffer: Data())
    }

    private func readRequest(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
            var buf = buffer
            if let data = data { buf.append(data) }

            if let headerEnd = buf.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = buf.subdata(in: 0..<headerEnd.lowerBound)
                let bodyData = buf.subdata(in: headerEnd.upperBound..<buf.count)

                guard let header = String(data: headerData, encoding: .utf8) else {
                    self.respond(conn, status: 400, contentType: "text/plain", body: "bad request")
                    return
                }

                var lines = header.components(separatedBy: "\r\n")
                let requestLine = lines.first ?? ""
                lines.removeFirst()

                var headers: [String: String] = [:]
                for line in lines {
                    if let colon = line.firstIndex(of: ":") {
                        let key = String(line[line.startIndex..<colon]).lowercased()
                        let value = String(line[line.index(after: colon)...])
                            .trimmingCharacters(in: .whitespaces)
                        headers[key] = value
                    }
                }

                let parts = requestLine.components(separatedBy: " ")
                guard parts.count >= 2 else {
                    self.respond(conn, status: 400, contentType: "text/plain", body: "bad request")
                    return
                }
                let method = parts[0]
                let rawPath = parts[1]
                let path = rawPath.components(separatedBy: "?").first ?? rawPath

                let contentLength = Int(headers["content-length"] ?? "0") ?? 0
                if bodyData.count >= contentLength {
                    let body = bodyData.prefix(contentLength)
                    self.handle(method: method, path: path, body: Data(body), conn: conn)
                } else if isComplete || error != nil {
                    conn.cancel()
                } else {
                    self.readRequest(conn, buffer: buf)
                }
            } else if isComplete || error != nil {
                conn.cancel()
            } else {
                self.readRequest(conn, buffer: buf)
            }
        }
    }

    // MARK: - Routing

    private func handle(method: String, path: String, body: Data, conn: NWConnection) {
        if method == "POST" && path == "/api" {
            guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let op = obj["op"] as? String else {
                respond(conn, status: 400, contentType: "text/plain", body: "bad api request")
                return
            }
            let args = (obj["args"] as? [String: Any]) ?? [:]
            let (status, text) = apiHandler?(op, args) ?? (500, "no handler")
            respond(conn, status: status, contentType: "application/json", body: text)
            return
        }

        if method == "GET" && (path == "/" || path == "/index.html") {
            serveStatic("dist/index.html", conn: conn)
            return
        }

        if method == "GET" && path.hasPrefix("/dist/") {
            let rel = String(path.dropFirst("/dist/".count))
            serveStatic("dist/" + rel, conn: conn)
            return
        }

        respond(conn, status: 404, contentType: "text/plain", body: "not found")
    }

    private func serveStatic(_ relative: String, conn: NWConnection) {
        let url = webRoot.appendingPathComponent(relative)
        guard let data = try? Data(contentsOf: url) else {
            respond(conn, status: 404, contentType: "text/plain", body: "not found: \(relative)")
            return
        }
        respond(conn, status: 200, contentType: Self.mimeType(for: url.pathExtension), body: data)
    }

    private func respond(_ conn: NWConnection, status: Int, contentType: String, body: Data) {
        var head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\n"
        head += "Content-Type: \(contentType); charset=utf-8\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Connection: close\r\n\r\n"

        var payload = Data(head.utf8)
        payload.append(body)

        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func respond(_ conn: NWConnection, status: Int, contentType: String, body: String) {
        respond(conn, status: status, contentType: contentType, body: Data(body.utf8))
    }

    static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "js", "mjs": return "text/javascript"
        case "css": return "text/css"
        case "json", "map": return "application/json"
        case "html", "htm": return "text/html"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "eot": return "application/vnd.ms-fontobject"
        case "icns": return "image/icns"
        default: return "application/octet-stream"
        }
    }
}
