//  Main.swift - SlimNaotu entry point.
//  SLIM-CHANGES: Swift port of app/src/main.ts. The Electron main process
//  is replaced by this native AppKit shell; the renderer code in dist/ is
//  reused unchanged through a Node compatibility layer (slim/web/node-shim.js).
//
//  Copyright (c) 2026 SlimNaotu contributors.
//  Original DesktopNaotu (c) Jack / NaoTu team, GPL-2.0.

import Cocoa

// Equivalent of Electron's `app.on("ready")`: no storyboard/nib, we drive
// NSApplication manually (works with Command Line Tools, no Xcode needed).
let app = NSApplication.shared
let controller = AppController.shared
app.delegate = controller
app.run()
