//  AppController.swift - application lifecycle.
//  SLIM-CHANGES: Swift port of the lifecycle parts of app/src/main.ts:
//   - app.on("ready")                        -> applicationDidFinishLaunching
//   - BrowserWindow creation                 -> makeWindow()
//   - app.on("open-file")                    -> application(_:openFile:)
//   - app.on("window-all-closed")/activate   -> reopen / terminate rules
//   - ipc "reqaction" "exit" handshake       -> quit handshake below
//
//  Copyright (c) 2026 SlimNaotu contributors.
//  Original DesktopNaotu (c) Jack / NaoTu team, GPL-2.0.

import Cocoa
import WebKit

let kMinWindowSize: CGFloat = 700
let kDefaultWindowWidth: CGFloat = 1000
let kDefaultWindowHeight: CGFloat = 800

final class AppController: NSObject, NSApplicationDelegate {

    static let shared = AppController()

    private(set) var server: LocalHTTPServer!
    private(set) var windows: [EditorWindowController] = []

    /// Files requested via open-file before any web view was ready
    /// (pendingOpenFile in main.ts).
    private var pendingOpenFiles: [String] = []

    /// Set while a quit handshake is in flight (Cmd+Q / dock quit).
    private var quitHandshakeActive = false

    // MARK: - Boot

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let server = LocalHTTPServer()
        server.webRoot = Bundle.main.resourceURL?.appendingPathComponent("web")
        server.apiHandler = { op, args in
            BridgeRouter.shared.handleSync(op: op, args: args)
        }
        do {
            try server.start()
        } catch {
            let alert = NSAlert()
            alert.messageText = "SlimNaotu 启动失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        self.server = server

        NSApp.mainMenu = AppMenu.shared.placeholderMenu()

        let conf = SlimConfig.shared
        let width = max(kMinWindowSize, conf.editorWindowWidth)
        let height = max(kMinWindowSize, conf.editorWindowHeight)
        _ = makeWindow(width: width, height: height)

        NSApp.activate(ignoringOtherApps: true)

        // Cold-start files (double-click in Finder) arrive here; the renderer
        // also scans argv, so only deliver what is not in argv (main.ts
        // performs the same de-duplication).
        let argv = CommandLine.arguments
        let queued = pendingOpenFiles.filter { !argv.contains($0) }
        pendingOpenFiles = []
        if !queued.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.deliver(openFiles: queued)
            }
        }
    }

    // MARK: - Windows

    @discardableResult
    func makeWindow(width: CGFloat, height: CGFloat, openFile: String? = nil) -> EditorWindowController {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.minSize = NSSize(width: kMinWindowSize, height: kMinWindowSize)
        win.title = "桌面版脑图"
        win.tabbingMode = .disallowed
        win.isReleasedWhenClosed = false
        win.backgroundColor = NSColor(srgbRed: 0xFB/255.0, green: 0xFB/255.0, blue: 0xFB/255.0, alpha: 1)

        let controller = EditorWindowController(window: win, openFile: openFile)
        windows.append(controller)

        win.center()
        // ready-to-show behaviour: reveal once the bundle has loaded.
        controller.load()
        return controller
    }

    func focusedController() -> EditorWindowController? {
        for c in windows where c.window?.isKeyWindow == true { return c }
        return windows.first
    }

    func controllers(for window: NSWindow?) -> EditorWindowController? {
        guard let window = window else { return nil }
        return windows.first { $0.window === window }
    }

    /// Forward an open-file request to the focused web view (ipc "open-file").
    func deliver(openFiles paths: [String]) {
        guard !paths.isEmpty else { return }
        if windows.isEmpty {
            pendingOpenFiles.append(contentsOf: paths)
            return
        }
        focusedController()?.sendOpenFiles(paths)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard ["km", "xmind", "mm"].contains(ext) else { return false }

        if windows.isEmpty {
            pendingOpenFiles.append(filename)
        } else {
            deliver(openFiles: [filename])
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            let conf = SlimConfig.shared
            _ = makeWindow(width: max(kMinWindowSize, conf.editorWindowWidth),
                           height: max(kMinWindowSize, conf.editorWindowHeight))
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // macOS convention, as in main.ts (window-all-closed keeps alive).
        false
    }

    // MARK: - Quit handshake
    //
    // Original flow (main.ts + exit.ts):
    //   window "close" -> save size -> ipc "action":"exit"
    //   renderer: HasSaved() ? ipc "reqaction":"exit" : bootbox.confirm -> "exit"
    //   main: safeExit = true -> app.quit()
    //
    // Native equivalent: the shell asks the renderer to run its save check and
    // the renderer answers through appBridge ("confirmExit").

    func windowShouldClose(_ window: NSWindow) -> Bool {
        guard let controller = controllers(for: window) else { return true }
        controller.saveWindowSize()
        controller.requestExitFromShell()
        return false   // real close happens after the renderer confirms
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitHandshakeActive { return .terminateLater }
        guard let controller = focusedController() else { return .terminateNow }

        quitHandshakeActive = true
        controller.requestExitFromShell()
        return .terminateLater
    }

    /// Renderer confirmed it is safe to exit (ipc "reqaction":"exit").
    func confirmExit(from controller: EditorWindowController) {
        controller.saveWindowSize()
        controller.window?.orderOut(nil)
        windows.removeAll { $0 === controller }
        controller.window?.close()

        if quitHandshakeActive {
            quitHandshakeActive = false
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        if windows.isEmpty {
            // Cmd+Q on the last window through the app menu: same handshake.
            NSApp.terminate(nil)
        }
    }

    /// `app.quit()` from the renderer (menu 文件 > 退出 / help.ts exitApp).
    func quitFromRenderer() {
        if quitHandshakeActive { return }
        guard let controller = focusedController() else {
            NSApp.terminate(nil)
            return
        }
        quitHandshakeActive = true
        controller.requestExitFromShell()
    }

    func closeFromRenderer(controller: EditorWindowController) {
        confirmExit(from: controller)
    }
}
