//  MenuBuilder.swift - native NSMenu driven by the renderer.
//  SLIM-CHANGES: Swift port of app/src/lib/menu.ts. The original built the
//  application menu from inside the renderer through @electron/remote
//  (Menu.buildFromTemplate / setApplicationMenu / getApplicationMenu).
//  Here the renderer serialises the very same template over the bridge; click
//  callbacks stay in JS (menu item ids are round-tripped), so every menu
//  action keeps its original implementation.
//
//  Copyright (c) 2026 SlimNaotu contributors.
//  Original DesktopNaotu (c) Jack / NaoTu team, GPL-2.0.

import Cocoa

final class AppMenu: NSObject {

    static let shared = AppMenu()

    /// Fallback menu before the renderer publishes its template
    /// (main.ts did Menu.setApplicationMenu(null)).
    func placeholderMenu() -> NSMenu {
        let main = NSMenu(title: "MainMenu")

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu(title: "SlimNaotu")
        appMenu.addItem(withTitle: "隐藏桌面版脑图",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他",
                                         action: #selector(NSApplication.hideOtherApplications(_:)),
                                         keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示",
                        action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appItem.submenu = appMenu
        return main
    }

    // MARK: - Installation

    /// template: array of item dictionaries coming from menu.ts.
    func install(template: [[String: Any]]) {
        let main = NSMenu(title: "MainMenu")

        // Application menu (macOS always shows one first).
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu(title: "SlimNaotu")
        appMenu.addItem(withTitle: "隐藏桌面版脑图",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他",
                                         action: #selector(NSApplication.hideOtherApplications(_:)),
                                         keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示",
                        action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appItem.submenu = appMenu

        for item in template {
            let top = NSMenuItem()
            top.title = item["label"] as? String ?? ""
            main.addItem(top)
            if let sub = item["submenu"] as? [[String: Any]] {
                top.submenu = build(sub, title: top.title)
            }
        }

        NSApp.mainMenu = main
    }

    private func build(_ items: [[String: Any]], title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = true

        for dict in items {
            let type = dict["type"] as? String
            if type == "separator" {
                menu.addItem(NSMenuItem.separator())
                continue
            }

            let label = dict["label"] as? String ?? ""
            let item = NSMenuItem()
            item.title = label

            if let role = dict["role"] as? String {
                switch role {
                case "cut": item.action = #selector(NSText.cut(_:))
                case "copy": item.action = #selector(NSText.copy(_:))
                case "paste": item.action = #selector(NSText.paste(_:))
                case "undo": item.action = Selector(("undo:"))
                case "redo": item.action = Selector(("redo:"))
                default: break
                }
                item.target = nil
            } else {
                item.target = self
                item.action = #selector(handleItem(_:))
            }

            if let id = dict["id"] as? String {
                item.representedObject = id
            }

            if type == "checkbox" {
                item.state = (dict["checked"] as? Bool == true) ? .on : .off
                item.tag = 1   // marks a checkbox: toggle state in handleItem
            }

            if let enabled = dict["enabled"] as? Bool {
                item.isEnabled = enabled
            }

            if let accelerator = dict["accelerator"] as? String {
                applyAccelerator(accelerator, to: item)
            }

            if let sub = dict["submenu"] as? [[String: Any]] {
                let submenu = build(sub, title: label)
                item.submenu = submenu
            }

            menu.addItem(item)
        }
        return menu
    }

    private func applyAccelerator(_ accelerator: String, to item: NSMenuItem) {
        var modifiers: NSEvent.ModifierFlags = []
        var key = ""

        for rawPart in accelerator.components(separatedBy: "+") {
            let part = rawPart.trimmingCharacters(in: .whitespaces).lowercased()
            switch part {
            case "cmdorctrl", "commandorcontrol", "cmd", "command":
                modifiers.insert(.command)
            case "shift":
                modifiers.insert(.shift)
            case "alt", "option":
                modifiers.insert(.option)
            case "ctrl", "control":
                modifiers.insert(.control)
            default:
                key = part
            }
        }

        guard !key.isEmpty else { return }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = modifiers
    }

    // MARK: - Clicks

    @objc private func handleItem(_ sender: NSMenuItem) {
        let jsID = sender.representedObject as? String ?? ""
        if sender.tag == 1 {
            // Checkbox items (自动保存): AppKit leaves toggling to us.
            sender.state = (sender.state == .on) ? .off : .on
        }
        let checked = (sender.state == .on)
        let script = "window.__naotuMenuClick(\(SlimJSON.encodeString(jsID)), \(checked ? "true" : "false"));"
        AppController.shared.focusedController()?.eval(script)
    }

    /// Enable/disable a custom item by id (renderer menu model mirror).
    func setEnabled(id: String, enabled: Bool) {
        guard let main = NSApp.mainMenu else { return }
        if let item = find(menu: main, id: id) {
            // Role-based items validate through the responder chain; leave
            // AppKit in charge of those (same behaviour Electron provided).
            if item.action == #selector(NSText.cut(_:)) || item.action == #selector(NSText.copy(_:))
                || item.action == #selector(NSText.paste(_:)) {
                return
            }
            item.isEnabled = enabled
        }
    }

    private func find(menu: NSMenu, id: String) -> NSMenuItem? {
        for item in menu.items {
            if let rep = item.representedObject as? String, rep == id { return item }
            if let sub = item.submenu, let hit = find(menu: sub, id: id) { return hit }
        }
        return nil
    }
}
