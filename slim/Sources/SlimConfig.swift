//  SlimConfig.swift - window size persistence shared with the renderer.
//  SLIM-CHANGES: Swift port of the window-size parts of app/src/main.ts
//  (mainWindow.getSize() -> naotuConf.save on close). The renderer's
//  naotuConf (dist/core/conf.js) owns every other field of the file; this
//  type only reads/patches editorWindowWidth/editorWindowHeight so the next
//  launch opens at the remembered size even before the web view exists.
//
//  Copyright (c) 2026 SlimNaotu contributors.
//  Original DesktopNaotu (c) Jack / NaoTu team, GPL-2.0.

import Foundation

final class SlimConfig {

    static let shared = SlimConfig()

    /// userData directory. Kept identical to the Electron build
    /// (Electron derives it from package.json "name": "desktopnaotu") so the
    /// existing config, backup directory and recent-file list carry over
    /// untouched.
    let userData: URL
    private let configURL: URL

    private var raw: [String: Any]

    var editorWindowWidth: CGFloat {
        get { (raw["editorWindowWidth"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1000 }
        set { raw["editorWindowWidth"] = Double(newValue) }
    }
    var editorWindowHeight: CGFloat {
        get { (raw["editorWindowHeight"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 800 }
        set { raw["editorWindowHeight"] = Double(newValue) }
    }

    init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let candidate = support.appendingPathComponent("desktopnaotu")
        userData = candidate
        configURL = candidate.appendingPathComponent("naotu.config.json")
        try? fm.createDirectory(at: candidate, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: configURL),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            raw = obj
        } else {
            raw = [:]
        }
    }

    /// Patch editorWindowWidth/Height back into the config file, preserving
    /// every other key (locale, defSavePath, recently, isAutoSave, ...).
    /// The renderer owns the file (dist/core/conf.js), so re-read it right
    /// before writing; otherwise the snapshot taken at launch would clobber
    /// changes made in the meantime (recently list, autosave flag, ...).
    func save() {
        var latest: [String: Any] = [:]
        if let data = try? Data(contentsOf: configURL),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            latest = obj
        }

        if let width = raw["editorWindowWidth"] { latest["editorWindowWidth"] = width }
        if let height = raw["editorWindowHeight"] { latest["editorWindowHeight"] = height }
        raw = latest

        guard JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw) else { return }
        try? data.write(to: configURL, options: .atomic)
    }

    var logDirectory: URL { userData.appendingPathComponent("logs") }
}
