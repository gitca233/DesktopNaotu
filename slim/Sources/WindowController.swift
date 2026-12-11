//  WindowController.swift - one editor window = one WKWebView.
//  SLIM-CHANGES: Swift port of BrowserWindow creation plus the renderer->main
//  channels that main.ts used to own:
//   - ipc "open-file"      -> sendOpenFiles()
//   - ipc "action":"exit"  -> requestExitFromShell()
//   - ipc "reqaction":"exit" -> AppController.confirmExit
//   - window-size persistence on close -> saveWindowSize()
//
//  The web view loads the unchanged front-end bundle from the loopback
//  server; a Node compatibility layer (node-shim.js) supplies require/fs/
//  electron/@electron/remote on top of the bridge implemented here.
//
//  Copyright (c) 2026 SlimNaotu contributors.
//  Original DesktopNaotu (c) Jack / NaoTu team, GPL-2.0.

import Cocoa
import WebKit

final class EditorWindowController: NSWindowController, NSWindowDelegate, WKScriptMessageHandler,
                                    WKUIDelegate, WKNavigationDelegate {

    let webView: WKWebView
    private let initialFile: String?
    private var didReveal = false

    init(window: NSWindow, openFile: String?) {
        self.initialFile = openFile

        let config = WKWebViewConfiguration()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        config.websiteDataStore = .default()

        let ucc = WKUserContentController()
        config.userContentController = ucc

        webView = WKWebView(frame: .zero, configuration: config)
        super.init(window: window)

        // Register the bridge handler and inject bootstrap now that self exists.
        ucc.add(self, name: "naotuBridge")

        // Bootstrap: everything the shell knows, available before page scripts.
        ucc.addUserScript(WKUserScript(source: bootstrapScript(),
                                       injectionTime: .atDocumentStart,
                                       forMainFrameOnly: true))

        webView.uiDelegate = self
        webView.navigationDelegate = self
        window.delegate = self
        window.contentView = webView
        if let file = openFile { pendingOpenFiles.append(file) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "naotuBridge")
    }

    // MARK: Loading

    func load() {
        guard let port = AppController.shared.server?.port, port != 0 else {
            SlimLog.error("no server port")
            return
        }
        guard let url = URL(string: "http://127.0.0.1:\(port)/dist/index.html") else { return }
        SlimLog.info("open url \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    private func bootstrapScript() -> String {
        var info: [String: Any] = [:]
        info["port"] = AppController.shared.server?.port ?? 0
        info["userData"] = SlimConfig.shared.userData.path
        info["logDir"] = SlimConfig.shared.logDirectory.path
        info["home"] = NSHomeDirectory()
        info["locale"] = Self.preferredLocale()
        info["version"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.2.3"
        info["argv"] = CommandLine.arguments
        info["execPath"] = Bundle.main.bundlePath
        info["platform"] = "darwin"
        info["selftest"] = CommandLine.arguments.contains("--selftest")
        if let file = initialFile { info["openFile"] = file }
        let json = SlimJSON.encodeAny(info)
        return "window.__SLIM_NATIVE = \(json);"
    }

    /// Electron's app.getLocale() equivalent, normalised to the app's
    /// four supported locales (define.ts Languages).
    static func preferredLocale() -> String {
        let id = Locale.preferredLanguages.first ?? "en"
        if id.hasPrefix("zh-Hant") || id.hasPrefix("zh-TW") || id.hasPrefix("zh-HK") { return "zh-TW" }
        if id.hasPrefix("zh") { return "zh-CN" }
        if id.hasPrefix("de") { return "de" }
        if id.hasPrefix("en") { return "en" }
        return "en"
    }

    // MARK: Renderer channels

    /// ipc "open-file": Swift -> renderer.
    /// Files that arrive before the bundle finished loading are queued and
    /// flushed in didFinish (main.ts kept a pendingOpenFile for this).
    func sendOpenFiles(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        guard didReveal else {
            pendingOpenFiles.append(contentsOf: paths)
            return
        }
        let json = SlimJSON.encodeAny(["paths": paths])
        eval("window.__naotuDispatchOpenFile(\(json));")
    }

    /// ipc "action":"exit": ask the renderer to run its save check and
    /// answer through confirmExit.
    func requestExitFromShell() {
        eval("window.__naotuRequestExit();")
    }

    /// Called by AppController after the renderer confirmed it is safe.
    func saveWindowSize() {
        guard let win = window else { return }
        let conf = SlimConfig.shared
        conf.editorWindowWidth = win.frame.width
        conf.editorWindowHeight = win.frame.height
        conf.save()
    }

    func eval(_ script: String) {
        webView.evaluateJavaScript(script) { _, error in
            if let error = error {
                SlimLog.warn("eval failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Hand the decision to the renderer (HasSaved / bootbox confirm),
        // exactly like main.ts did before quitting.
        _ = AppController.shared.windowShouldClose(sender)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        saveWindowSize()
    }

    // MARK: WKScriptMessageHandler - async bridge

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? String,
              let dict = SlimJSON.decodeDict(from: body),
              let id = dict["id"] as? String,
              let op = dict["op"] as? String else {
            SlimLog.error("bridge: malformed message")
            return
        }
        let args = (dict["args"] as? [String: Any]) ?? [:]

        DispatchQueue.main.async {
            let result = BridgeRouter.shared.handleAsync(op: op, args: args, controller: self)
            var payload: [String: Any] = ["id": id, "ok": result.ok]
            if let data = result.data { payload["data"] = data }
            if let error = result.error { payload["error"] = error }
            let json = SlimJSON.encodeAny(payload)
            self.eval("window.__naotuBridgeReply(\(json));")
        }
    }

    // MARK: Delegates

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !didReveal {
            didReveal = true
            window?.makeKeyAndOrderFront(nil)
        }
        if !pendingOpenFiles.isEmpty {
            let queued = pendingOpenFiles
            pendingOpenFiles = []
            sendOpenFiles(queued)
        }
    }
    private var pendingOpenFiles: [String] = []

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        SlimLog.error("webview load failed: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            let host = url.host ?? ""
            if host != "127.0.0.1" && host != "localhost" {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }
}
