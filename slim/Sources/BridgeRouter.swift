//  BridgeRouter.swift - JS <-> Swift bridge implementation.
//  SLIM-CHANGES: Swift port of the API surface the renderer used to obtain
//  from Electron (see the port spec):
//    fs.*                      -> handleSync (HTTP /api, background thread)
//    remote.dialog.*           -> dialogOpen / dialogSave (NSOpenPanel/NSSavePanel)
//    remote.shell.*            -> showItemInFolder / openExternal
//    remote.BrowserWindow.*    -> setTitle / maximize / minimize / toggleDevTools
//    remote.Menu.*             -> setMenu / menuEnabled  (AppMenu)
//    remote.app.*              -> quit / getLocale / getPath (bootstrap)
//    child_process.exec        -> exec (new window instead of a new process)
//    ipc "reqaction":"exit"    -> confirmExit
//
//  Synchronous operations (fs) are served through the loopback HTTP server so
//  that dist/core/io.ts and every other module keeps calling readFileSync /
//  writeFileSync exactly as before.
//
//  Copyright (c) 2026 SlimNaotu contributors.
//  Original DesktopNaotu (c) Jack / NaoTu team, GPL-2.0.

import Cocoa
import UniformTypeIdentifiers

final class BridgeRouter {

    static let shared = BridgeRouter()

    struct Result {
        let ok: Bool
        let data: Any?
        let error: String?

        static func success(_ data: Any?) -> Result { Result(ok: true, data: data, error: nil) }
        static func failure(_ message: String) -> Result { Result(ok: false, data: nil, error: message) }
    }

    private let fm = FileManager.default

    private var distDir: URL? {
        AppController.shared.server?.webRoot.appendingPathComponent("dist")
    }

    // MARK: - Path mapping
    //
    // "/dist/..." addresses the bundled front-end (the renderer treats it as
    // its own __dirname, e.g. join(__dirname, "../locale/en.json")).
    // Everything else is a real file system path.
    private func url(for path: String) -> URL? {
        if path == "/dist" { return distDir }
        if path.hasPrefix("/dist/") {
            let rel = String(path.dropFirst("/dist/".count))
            return distDir?.appendingPathComponent(rel)
        }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    private func str(_ args: [String: Any], _ key: String) -> String {
        args[key] as? String ?? ""
    }

    // MARK: - Synchronous operations (HTTP thread)

    func handleSync(op: String, args: [String: Any]) -> (Int, String) {
        do {
            let data = try syncOp(op, args)
            return (200, SlimJSON.encodeAny(data))
        } catch {
            let message = error.localizedDescription
            SlimLog.error("sync bridge \(op) failed: \(message)")
            return (500, SlimJSON.encodeString(message))
        }
    }

    private func syncOp(_ op: String, _ args: [String: Any]) throws -> Any {
        switch op {
        case "fsExists":
            guard let u = url(for: str(args, "path")) else { return ["exists": false] }
            return ["exists": fm.fileExists(atPath: u.path)]

        case "fsRead":
            guard let u = url(for: str(args, "path")) else { throw bridgeError("bad path") }
            let data = try Data(contentsOf: u)
            if (args["b64"] as? Bool) == true {
                return ["b64": data.base64EncodedString()]
            }
            return ["text": String(decoding: data, as: UTF8.self)]

        case "fsWrite":
            guard let u = url(for: str(args, "path")) else { throw bridgeError("bad path") }
            let data: Data
            if let b64 = args["b64"] as? String, let decoded = Data(base64Encoded: b64) {
                data = decoded
            } else {
                data = Data(str(args, "text").utf8)
            }
            let parent = u.deletingLastPathComponent()
            if !fm.fileExists(atPath: parent.path) {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try data.write(to: u)
            return ["ok": true]

        case "fsAppend":
            guard let u = url(for: str(args, "path")) else { throw bridgeError("bad path") }
            let text = str(args, "text")
            if !fm.fileExists(atPath: u.path) {
                try Data(text.utf8).write(to: u)
            } else {
                let handle = try FileHandle(forWritingTo: u)
                handle.seekToEndOfFile()
                handle.write(Data(text.utf8))
                try handle.close()
            }
            return ["ok": true]

        case "fsMkdir":
            guard let u = url(for: str(args, "path")) else { throw bridgeError("bad path") }
            try fm.createDirectory(at: u, withIntermediateDirectories: true)
            return ["ok": true]

        case "fsList":
            guard let u = url(for: str(args, "path")) else { throw bridgeError("bad path") }
            let names = try fm.contentsOfDirectory(atPath: u.path)
            let entries: [[String: Any]] = names.map { name in
                var mtime: Double = 0
                var isDir = false
                if let attrs = try? fm.attributesOfItem(atPath: u.appendingPathComponent(name).path) {
                    if let date = attrs[.modificationDate] as? Date { mtime = date.timeIntervalSince1970 * 1000 }
                    isDir = (attrs[.type] as? FileAttributeType) == .typeDirectory
                }
                return ["name": name, "mtimeMs": mtime, "isDir": isDir]
            }
            return ["entries": entries]

        case "fsStat":
            guard let u = url(for: str(args, "path")) else { throw bridgeError("bad path") }
            let attrs = try fm.attributesOfItem(atPath: u.path)
            var mtime: Double = 0
            if let date = attrs[.modificationDate] as? Date { mtime = date.timeIntervalSince1970 * 1000 }
            return ["mtimeMs": mtime,
                    "size": (attrs[.size] as? NSNumber)?.doubleValue ?? 0,
                    "isDir": (attrs[.type] as? FileAttributeType) == .typeDirectory]

        case "fsDelete":
            guard let u = url(for: str(args, "path")) else { throw bridgeError("bad path") }
            try fm.removeItem(at: u)
            return ["ok": true]

        case "fsEmptyDir":
            guard let u = url(for: str(args, "path")) else { throw bridgeError("bad path") }
            if let names = try? fm.contentsOfDirectory(atPath: u.path) {
                for name in names {
                    let child = u.appendingPathComponent(name)
                    if (try? fm.attributesOfItem(atPath: child.path))?[.type] as? FileAttributeType == .typeDirectory {
                        try? fm.removeItem(at: child)
                    } else {
                        try? fm.removeItem(at: child)
                    }
                }
            }
            return ["ok": true]

        default:
            throw bridgeError("unsupported sync op \(op)")
        }
    }

    private func bridgeError(_ message: String) -> NSError {
        NSError(domain: "SlimNaotuBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: - Asynchronous operations (main thread)

    func handleAsync(op: String, args: [String: Any], controller: EditorWindowController) -> Result {
        switch op {
        case "dialogOpen":   return showOpenPanel(args)
        case "dialogSave":   return showSavePanel(args)
        case "setMenu":
            guard let template = args["template"] as? [[String: Any]] else {
                return .failure("bad menu template")
            }
            AppMenu.shared.install(template: template)
            SlimLog.info("menu installed: \(template.count) top-level, labels: \(template.compactMap { $0["label"] as? String })")
            return .success(["ok": true])

        case "menuEnabled":
            AppMenu.shared.setEnabled(id: str(args, "id"), enabled: (args["enabled"] as? Bool) ?? true)
            return .success(["ok": true])

        case "setTitle":
            controller.window?.title = str(args, "title")
            SlimLog.info("window title -> \(str(args, "title"))")
            return .success(["ok": true])

        case "maximize":
            controller.window?.zoom(nil)
            return .success(["ok": true])

        case "minimize":
            controller.window?.miniaturize(nil)
            return .success(["ok": true])

        case "toggleDevTools":
            if #available(macOS 13.3, *) { controller.webView.isInspectable = true }
            return .success(["ok": true])

        case "showItemInFolder":
            let path = str(args, "path")
            NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: (path as NSString).deletingLastPathComponent)
            return .success(["ok": true])

        case "openExternal":
            if let u = URL(string: str(args, "url")) { NSWorkspace.shared.open(u) }
            return .success(["ok": true])

        case "newWindow":
            let path = args["path"] as? String
            let conf = SlimConfig.shared
            _ = AppController.shared.makeWindow(width: max(kMinWindowSize, conf.editorWindowWidth),
                                               height: max(kMinWindowSize, conf.editorWindowHeight),
                                               openFile: path)
            return .success(["ok": true])

        case "exec":
            return execCommand(str(args, "command"))

        case "quit":
            AppController.shared.quitFromRenderer()
            return .success(["ok": true])

        case "confirmExit":
            AppController.shared.confirmExit(from: controller)
            return .success(["ok": true])

        case "diag":
            if let kind = args["kind"] as? String, kind == "boot-state",
               let state = args["state"] as? [String: Any] {
                SlimLog.info("renderer boot state: \(state)")
            } else if let kind = args["kind"] as? String, kind == "selftest",
                      let list = args["results"] as? [[String: Any]] {
                let failed = list.filter { ($0["ok"] as? Bool) != true }
                for item in list {
                    let ok = (item["ok"] as? Bool) == true ? "PASS" : "FAIL"
                    SlimLog.info("selftest \(ok) \(item["name"] as? String ?? "") \(item["detail"] as? String ?? "")")
                }
                SlimLog.info("selftest summary: \(list.count - failed.count)/\(list.count) passed")
            } else if (args["kind"] as? String) == "js-rejection" {
                // WebKit reports the rejected expression; renders as a long
                // multi-line string. Informational only (exports still resolve).
                SlimLog.info("renderer rejection (informational)")
            } else {
                SlimLog.warn("renderer diag: \(args)")
            }
            return .success(["ok": true])

        default:
            return .failure("unsupported async op \(op)")
        }
    }

    // MARK: - Panels

    private func showOpenPanel(_ args: [String: Any]) -> Result {
        let options = (args["options"] as? [String: Any]) ?? [:]
        let panel = NSOpenPanel()
        let properties = (options["properties"] as? [String]) ?? []
        panel.canChooseFiles = true
        panel.canChooseDirectories = properties.contains("openDirectory")
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        if let dir = options["defaultPath"] as? String, !dir.isEmpty {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dir, isDirectory: &isDir) {
                panel.directoryURL = isDir.boolValue ? URL(fileURLWithPath: dir)
                                                      : URL(fileURLWithPath: (dir as NSString).deletingLastPathComponent)
            }
        }

        apply(filters: options["filters"], to: panel)

        if panel.runModal() == .OK, let chosen = panel.url {
            return .success(["filePaths": [chosen.path]])
        }
        return .success(["filePaths": []])
    }

    private func showSavePanel(_ args: [String: Any]) -> Result {
        let options = (args["options"] as? [String: Any]) ?? [:]
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        if let title = options["title"] as? String { panel.title = title }

        if let def = options["defaultPath"] as? String, !def.isEmpty {
            let dir = (def as NSString).deletingLastPathComponent
            let name = (def as NSString).lastPathComponent
            if !dir.isEmpty { panel.directoryURL = URL(fileURLWithPath: dir) }
            if !name.isEmpty { panel.nameFieldStringValue = name }
        }

        apply(filters: options["filters"], to: panel)

        if panel.runModal() == .OK, let chosen = panel.url {
            return .success(["filePath": chosen.path])
        }
        return .success(["filePath": ""])
    }

    private func apply(filters: Any?, to panel: NSSavePanel) {
        guard let filters = filters as? [[String: Any]] else { return }
        let extensions = filters.flatMap { ($0["extensions"] as? [String]) ?? [] }
        guard !extensions.isEmpty else { return }

        // Prefer allowedContentTypes (macOS 11+); allowedFileTypes still works
        // but is deprecated.
        let types = extensions.compactMap { ext -> UTType? in
            if #available(macOS 11.0, *) { return UTType(filenameExtension: ext) }
            return nil
        }
        if !types.isEmpty { panel.allowedContentTypes = types }
        panel.allowsOtherFileTypes = false
    }

    // MARK: - child_process.exec

    /// The original spawned a second Electron process
    /// (`exec(process.execPath + " <file>")`) for new-window/clone-file.
    /// A native shell simply opens another window; the optional trailing
    /// path argument is handed to it.
    private func execCommand(_ command: String) -> Result {
        var filePath: String?
        if let range = command.range(of: "\"") {
            let rest = command[range.lowerBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let trimmed = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, (trimmed as NSString).pathExtension.lowercased() != "" {
                filePath = trimmed
            }
        }
        let conf = SlimConfig.shared
        _ = AppController.shared.makeWindow(width: max(kMinWindowSize, conf.editorWindowWidth),
                                           height: max(kMinWindowSize, conf.editorWindowHeight),
                                           openFile: filePath)
        return .success(["output": ""])
    }
}
