import AppKit
import WebKit

extension Browser {
    func setMenus() {
        let top = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = top.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            return submenu
        }
        func command(
            _ m: NSMenu, _ label: String, _ action: String, _ key: String = "",
            _ flags: NSEvent.ModifierFlags = .command
        ) {
            let item = m.addItem(withTitle: label, action: #selector(performMenu(_:)), keyEquivalent: key)
            item.representedObject = action
            item.target = self
            item.keyEquivalentModifierMask = flags
        }
        let app = menu("Клевер")
        command(app, "О Клевере", "about")
        command(app, "Настройки…", "settings", ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Скрыть Клевер", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(
            withTitle: "Завершить Клевер", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let tabs = menu("Вкладки")
        command(tabs, "Новая вкладка", "new", "t")
        command(tabs, "Закрыть вкладку", "close", "w")
        command(tabs, "Вернуть вкладку", "restore", "t", [.command, .shift])
        tabs.addItem(.separator())
        command(tabs, "Назад", "back", "[")
        command(tabs, "Вперёд", "forward", "]")
        command(tabs, "Обновить или остановить", "reload", "r")
        command(tabs, "Перейти к адресу", "address", "l")
        let edit = menu("Правка")
        for (title, action, key) in [
            ("Отменить", "undo:", "z"), ("Повторить", "redo:", "Z"), ("Вырезать", "cut:", "x"),
            ("Скопировать", "copy:", "c"), ("Вставить", "paste:", "v"), ("Выбрать всё", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let view = menu("Вид")
        command(view, "Увеличить", "plus", "=")
        command(view, "Уменьшить", "minus", "-")
        command(view, "Исходный размер", "reset", "0")
        command(view, "Оформление", "theme")
        command(view, "Режим Game", "game", "g", [.command, .shift])
        command(view, "Боковая панель", "sidebar")
        command(view, "На весь экран", "full", "f", [.control, .command])
        let library = menu("Библиотека")
        command(library, "Переключить закладку", "bookmark", "d")
        command(library, "Закладки", "bookmarks", "o", [.command, .shift])
        command(library, "История", "history", "y")
        command(library, "Загрузки", "downloads", "j")
        let win = menu("Окно")
        win.addItem(withTitle: "Свернуть", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Масштабировать", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = win
        NSApp.mainMenu = top
    }
    @objc func performMenu(_ item: NSMenuItem) {
        if let name = item.representedObject as? String { run(name) }
    }
    func run(_ name: String) {
        guard ready else { return }
        switch name {
        case "new": newTab()
        case "close": closeTab(selected)
        case "restore": reopen()
        case "reload": reload()
        case "back": selected.view?.goBack()
        case "forward": selected.view?.goForward()
        case "plus": zoom(selected.zoom + 0.1)
        case "minus": zoom(selected.zoom - 0.1)
        case "reset": zoom(1)
        case "full": window.toggleFullScreen(nil)
        default: ui(name)
        }
    }
    func key(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .control, .shift, .option])
        if e.keyCode == 103 || (e.keyCode == 53 && full) {
            run("full")
            return true
        }
        if flags == .option && [123, 124].contains(e.keyCode) {
            run(e.keyCode == 123 ? "back" : "forward")
            return true
        }
        let ctrl = flags.contains(.control)
        let shift = flags.contains(.shift)
        guard ready, !flags.contains(.option), ctrl != flags.contains(.command) else { return false }
        if ctrl && [48, 116, 121].contains(e.keyCode), let i = tabs.firstIndex(where: { $0 === selected }) {
            let step = (shift || e.keyCode == 116) ? -1 : 1
            select(tabs[(i + step + tabs.count) % tabs.count])
            return true
        }
        let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        if !shift, let i = digits.firstIndex(of: e.keyCode) {
            if i == 8 { select(tabs[tabs.count - 1]) } else if i < tabs.count { select(tabs[i]) }
            return true
        }
        let shortcuts: [UInt16: String] =
            shift
            ? [17: "restore", 31: "bookmarks", 5: "game", 24: "plus"]
            : [
                17: "new", 13: "close", 37: "address", 2: "bookmark", 38: "downloads", 43: "settings",
                15: "reload", 24: "plus", 27: "minus", 29: "reset", 16: "history",
            ]
        if ctrl && !shift && e.keyCode == 4 {
            run("history")
            return true
        }
        if let name = shortcuts[e.keyCode] {
            run(name)
            return true
        }
        return false
    }
}
