import AppKit

@main
enum MozhiApp {
    static let nightModePreference = "nightMode"

    static func main() {
        if CommandLine.arguments.dropFirst().first == "--mcp" {
            NativeMCP.run()
            return
        }
        #if MOZHI_VERIFY
        // Run file-only checks before AppKit can open the fixture directory as a document.
        if CommandLine.arguments.contains("--windows-roundtrip"), let folder = EditorVerification.folder {
            EditorVerification.run(at: folder)
            return
        }
        #endif
        let app = NSApplication.shared
        let documents = RecentDocumentController()
        let delegate = MozhiDelegate()
        app.delegate = delegate
        app.setActivationPolicy(CommandLine.arguments.contains("--mcp-app") ? .accessory : .regular)
        let night = UserDefaults.standard.bool(forKey: nightModePreference)
        app.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        delegate.installMenus()
        app.run()
        withExtendedLifetime((delegate, documents)) {}
    }
}

final class MozhiDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private struct ClipboardCopy {
        let text: String
        let confirmation: String
        let surface: EditorSurface?
        let pasteboard: NSPasteboard
    }

    private var mcpListener: MCPListener?

    private var currentEditor: EditorController? {
        (NSApp.keyWindow?.windowController as? EditorController)
            ?? (NSApp.mainWindow?.windowController as? EditorController)
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if sender.activationPolicy() == .accessory { return false }
        #if MOZHI_VERIFY
        if CommandLine.arguments.contains("--verify") { return false }
        #endif
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if sender.activationPolicy() == .accessory { sender.setActivationPolicy(.regular) }
        if !flag, !sender.windows.contains(where: { $0.isMiniaturized }) {
            showRecentDocuments()
            return false
        }
        return true
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        guard applicationShouldOpenUntitledFile(sender) else { return false }
        showRecentDocuments()
        return true
    }

    @objc func showRecentDocuments() {
        let editors = NSApp.orderedWindows.lazy.filter { $0.isVisible || $0.isMiniaturized }
        if let editor = currentEditor ?? editors.compactMap({ $0.windowController as? EditorController }).first {
            if editor.window?.isMiniaturized == true { editor.window?.deminiaturize(nil) }
            editor.showRecentDocuments()
            editor.showWindow(nil)
            return
        }
        do {
            let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true)
            (document.windowControllers.first as? EditorController)?.showRecentDocuments()
        } catch { NSApp.presentError(error) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSDocumentController.shared.autosavingDelay = 2
        #if MOZHI_VERIFY
        if let folder = EditorVerification.folder {
            DispatchQueue.main.async { EditorVerification.run(at: folder) }
            return
        }
        #endif
        do { mcpListener = try MCPListener(handler: MCPDocuments.handle) }
        catch {
            NSLog("墨枝本地 MCP：%@", error.localizedDescription)
            if NSApp.activationPolicy() == .accessory { NSApp.terminate(nil) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) { mcpListener?.stop() }

    func installMenus() {
        let bar = NSMenu()
        NSApp.mainMenu = bar
        let app = addMenu("墨枝", to: bar)
        add("关于墨枝", #selector(about), to: app, target: self)
        app.addItem(.separator())
        add("隐藏墨枝", #selector(NSApplication.hide(_:)), key: "h", to: app)
        add("退出墨枝", #selector(NSApplication.terminate(_:)), key: "q", to: app)

        let file = addMenu("文件", to: bar)
        add("新建", #selector(NSDocumentController.newDocument(_:)), key: "n", to: file, target: NSDocumentController.shared)
        add("打开…", #selector(NSDocumentController.openDocument(_:)), key: "o", to: file, target: NSDocumentController.shared)
        add("最近打开", #selector(showRecentDocuments), key: "o", modifiers: [.command, .shift], to: file, target: self)
        add("关闭", #selector(NSWindow.performClose(_:)), key: "w", to: file)
        file.addItem(.separator())
        command("保存", #selector(EditorController.saveFile), key: "s", to: file)
        command("另存为…", #selector(EditorController.saveAsFile), key: "s", modifiers: [.command, .shift], to: file)
        command("重命名文件", #selector(EditorController.renameFile), to: file)
        command("打开本地导图文件夹", #selector(EditorController.openLocalLibrary), to: file)
        file.addItem(.separator())
        let exports = NSMenu(title: "导出")
        let exportItem = NSMenuItem(title: "导出", action: nil, keyEquivalent: "")
        file.addItem(exportItem)
        file.setSubmenu(exports, for: exportItem)
        command("所有画布 · XMind (.xmind)…", #selector(EditorController.exportXMind), to: exports)
        command("当前画布 · PNG…", #selector(EditorController.exportPNG), to: exports)
        command("当前画布 · PDF…", #selector(EditorController.exportPDF), to: exports)
        command("所有画布 · Markdown (.md)…", #selector(EditorController.exportMarkdown), to: exports)

        let edit = addMenu("编辑", to: bar)
        add("撤销", #selector(undo(_:)), key: "z", to: edit, target: self)
        add("重做", #selector(redo(_:)), key: "z", modifiers: [.command, .shift], to: edit, target: self)
        edit.addItem(.separator())
        add("剪切", #selector(MapCanvas.cut(_:)), key: "x", to: edit)
        add("复制", #selector(MapCanvas.copy(_:)), key: "c", to: edit)
        add("粘贴", #selector(MapCanvas.paste(_:)), key: "v", to: edit)
        add("全选", #selector(NSResponder.selectAll(_:)), key: "a", to: edit)
        edit.addItem(.separator())
        command("查找主题", #selector(EditorController.findTopic), key: "f", to: edit)

        let topic = addMenu("主题", to: bar)
        command("添加子主题", #selector(EditorController.addChild), to: topic)
        command("添加同级主题", #selector(EditorController.addSibling), to: topic)
        command("添加自由主题", #selector(EditorController.addDetached), to: topic)
        topic.addItem(.separator())
        command("编辑主题名称", #selector(EditorController.renameTopic), to: topic)
        command("添加概要", #selector(EditorController.addSummary), to: topic)
        command("添加外框", #selector(EditorController.addBoundary), to: topic)
        command("添加关联线", #selector(EditorController.startRelationship), to: topic)
        command("折叠或展开分支", #selector(EditorController.foldTopic), key: "/", to: topic)
        command("删除主题", #selector(EditorController.deleteTopic), to: topic)

        let insert = addMenu("插入", to: bar)
        TopicInsert.addItems(to: insert, target: self, action: #selector(insertTopicDetail(_:)))
        insert.addItem(.separator())
        command("图片…", #selector(EditorController.insertImages), to: insert)
        command("文件…", #selector(EditorController.insertFiles), to: insert)

        let view = addMenu("画布", to: bar)
        command("新增画布", #selector(EditorController.addSheet), key: "n", modifiers: [.command, .option], to: view)
        command("重命名当前画布", #selector(EditorController.renameSheet), to: view)
        command("删除当前画布", #selector(EditorController.deleteSheet), to: view)
        view.addItem(.separator())
        command("显示或隐藏大纲侧栏", #selector(EditorController.toggleOutline), key: "1", to: view)
        command("切换夜间模式", #selector(EditorController.toggleNightMode), key: "2", to: view)
        command("切换导图／大纲视图", #selector(EditorController.toggleOutlineView), key: "3", to: view)
        view.addItem(.separator())
        command("适应画布", #selector(EditorController.fit), key: "0", to: view)
        command("放大", #selector(EditorController.zoomIn), key: "=", to: view)
        command("缩小", #selector(EditorController.zoomOut), key: "-", to: view)

        let windows = addMenu("窗口", to: bar)
        NSApp.windowsMenu = windows
        add("最小化", #selector(NSWindow.performMiniaturize(_:)), key: "m", to: windows)
        add("将所有窗口置于前方", #selector(NSApplication.arrangeInFront(_:)), to: windows)
        let help = addMenu("帮助", to: bar)
        NSApp.helpMenu = help
        add("打开示例导图", #selector(openExample), to: help, target: self)
        let shortcutItem = NSMenuItem(title: "键盘快捷键", action: nil, keyEquivalent: "")
        help.addItem(shortcutItem)
        help.setSubmenu(shortcutMenu(), for: shortcutItem)
    }

    private func addMenu(_ title: String, to bar: NSMenu) -> NSMenu {
        let item = NSMenuItem()
        let menu = NSMenu(title: title)
        item.submenu = menu
        bar.addItem(item)
        return menu
    }

    @objc func showAIConnectionMenu(_ button: NSButton) {
        let surface = button.window?.contentView as? EditorSurface
        aiConnectionMenu(in: surface).popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 3), in: button)
    }

    func aiConnectionMenu(in surface: EditorSurface? = nil, pasteboard: NSPasteboard = .general) -> NSMenu {
        let menu = NSMenu(title: "AI 连接")
        let toggle = add("允许本地 AI 控制", #selector(toggleLocalMCP(_:)), to: menu, target: self)
        toggle.state = MCPDocuments.enabled ? .on : .off
        guard let path = Bundle.main.executableURL?.path else { return menu }
        let server: MapObject = ["command": path, "args": ["--mcp"]]
        let config: MapObject = ["mcpServers": ["mozhi": server]]
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return menu }
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let choices = [
            (label: "复制 MCP 配置（JSON）", text: String(decoding: data, as: UTF8.self), confirmation: "已复制 MCP 配置"),
            (label: "复制 Codex 添加命令", text: "codex mcp add mozhi -- \(quoted) --mcp", confirmation: "已复制 Codex 添加命令")
        ]
        menu.addItem(.separator())
        for choice in choices {
            let item = add(choice.label, #selector(copyAIConnectionText(_:)), to: menu, target: self)
            item.representedObject = ClipboardCopy(text: choice.text, confirmation: choice.confirmation,
                                                  surface: surface, pasteboard: pasteboard)
        }
        return menu
    }

    @objc private func toggleLocalMCP(_ item: NSMenuItem) {
        MCPDocuments.enabled.toggle()
        item.state = MCPDocuments.enabled ? .on : .off
    }

    @objc private func copyAIConnectionText(_ item: NSMenuItem) {
        guard let copy = item.representedObject as? ClipboardCopy else { return }
        copy.pasteboard.clearContents()
        let copied = copy.pasteboard.setString(copy.text, forType: .string)
        (copy.surface ?? currentEditor?.surface)?.showClipboardFeedback(copied ? copy.confirmation : "复制失败，请重试", copied: copied)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [.command],
                     to menu: NSMenu, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
        return item
    }

    private func command(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [.command],
                         to menu: NSMenu) {
        let item = add(title, #selector(dispatch(_:)), key: key, modifiers: modifiers, to: menu, target: self)
        item.representedObject = NSStringFromSelector(action)
    }

    @objc private func dispatch(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        _ = currentEditor?.perform(NSSelectorFromString(name))
    }

    @objc private func insertTopicDetail(_ sender: NSMenuItem) { currentEditor?.insertTopicDetail(sender) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(insertTopicDetail(_:)) { return currentEditor != nil }
        if menuItem.action == #selector(dispatch(_:)) {
            if menuItem.representedObject as? String == NSStringFromSelector(#selector(EditorController.findTopic)) {
                let inRecents = currentEditor?.surface.showsRecents == true
                menuItem.title = inRecents ? "查找导图" : "查找主题"
                return currentEditor != nil
            }
            return currentEditor != nil
        }
        if menuItem.action == #selector(undo(_:)) { return activeUndoManager()?.canUndo == true }
        if menuItem.action == #selector(redo(_:)) { return activeUndoManager()?.canRedo == true }
        return true
    }

    private func activeUndoManager() -> UndoManager? {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView, let undo = text.undoManager { return undo }
        return (currentEditor?.document as? MindDocument)?.history
    }

    @objc private func undo(_ sender: Any?) { activeUndoManager()?.undo() }
    @objc private func redo(_ sender: Any?) { activeUndoManager()?.redo() }

    @objc private func openExample() {
        do {
            let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true)
            (document as? MindDocument)?.useExample()
        } catch {
            if let currentEditor { currentEditor.reportError(error) }
            else { NSApp.presentError(error) }
        }
    }

    @objc private func about() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "墨枝",
            .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            .credits: NSAttributedString(string: "本地思维导图编辑器\n打开、编辑和保存 .xmind 文件")
        ])
    }

    private func shortcutMenu() -> NSMenu {
        let menu = NSMenu(title: "键盘快捷键")
        menu.autoenablesItems = false
        for title in ["Tab  添加子主题", "Return  添加同级主题", "⇧ Return  编辑主题名称",
                      "空格  编辑选中的主题", "方向键  在画布上选择主题", "拖动空白处  框选主题",
                      "⌘ 或 ⇧ 单击  多选主题", "双击空白处  添加自由主题", "按住空格或鼠标右键拖动  平移画布",
                      "⌘3  切换导图／大纲视图", "Delete  删除选中项", "⌘/  折叠或展开分支",
                      "⌘F  查找主题", "⌘0  适应画布", "⌘S  保存 .xmind"] {
            menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        return menu
    }
}
