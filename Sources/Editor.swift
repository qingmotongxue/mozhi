import AppKit
import UniformTypeIdentifiers

@objc(MindDocument)
final class MindDocument: NSDocument {
    enum ChangeScope { case document, relationships }
    static let xmindType = "org.xmind.openformat.xmind"

    private(set) var workbook = Workbook()
    private(set) var container = XMindFile()
    let mcpID = mapID()
    private(set) var mcpRevision = 0
    var mcpLocation: (sheetID: String, topicID: String)?
    let history = UndoManager()
    private let images = NSCache<NSString, NSImage>()
    private var missingImages = Set<String>()
    private var openedAttachmentFolder: URL?

    override init() {
        super.init()
        hasUndoManager = false
        history.groupsByEvent = false
        history.levelsOfUndo = 40
        images.totalCostLimit = 10 * 1024 * 1024
    }

    deinit {
        if let openedAttachmentFolder { try? FileManager.default.removeItem(at: openedAttachmentFolder) }
    }

    override class var autosavesInPlace: Bool { true }
    override class var autosavesDrafts: Bool { false }

    override func read(from url: URL, ofType typeName: String) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var decoded = Workbook()
        container = try XMindFile(data: data, workbook: &decoded)
        workbook = decoded
        mcpRevision += 1
        images.removeAllObjects()
        missingImages.removeAll()
    }

    override func data(ofType typeName: String) throws -> Data {
        try container.encode(workbook)
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        super.save(to: url, ofType: typeName, for: saveOperation) { error in
            if error == nil, saveOperation == .saveOperation || saveOperation == .saveAsOperation {
                RecentDocuments.record(url)
            }
            completionHandler(error)
        }
    }

    func exportCopy(to url: URL, completion: @escaping (Error?) -> Void) {
        guard NSDocumentController.shared.document(for: url) == nil else {
            completion(CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "该文件已打开，请为 XMind 副本选择另一个文件名。"
            ]))
            return
        }
        save(to: url, ofType: Self.xmindType, for: .saveToOperation, completionHandler: completion)
    }

    func saveWorkbook(to url: URL, format: WorkbookFormat, completion: @escaping (Error?) -> Void) {
        guard url.pathExtension.lowercased() == format.rawValue else {
            completion(CocoaError(.fileWriteInvalidFileName, userInfo: [
                NSLocalizedDescriptionKey: "文件名需以 .\(format.rawValue) 结尾。"
            ]))
            return
        }
        switch format {
        case .markdown:
            do {
                try Data(workbook.markdown().utf8).write(to: url, options: .atomic)
                completion(nil)
            } catch { completion(error) }
        case .xmind:
            if let other = NSDocumentController.shared.document(for: url), other !== self {
                completion(CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "该导图已打开，请选择另一个文件名。"]))
                return
            }
            let operation: SaveOperationType = url.standardizedFileURL == fileURL?.standardizedFileURL ? .saveOperation : .saveAsOperation
            save(to: url, ofType: Self.xmindType, for: operation, completionHandler: completion)
        }
    }

    static func localLibrary() throws -> URL {
        let files = FileManager.default
        #if MOZHI_VERIFY
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("导图验收", isDirectory: true)
        #else
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("墨枝", isDirectory: true).appendingPathComponent("导图", isDirectory: true)
        #endif
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func renameFile(to text: String, completion: @escaping (Error?) -> Void) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = typed.lowercased().hasSuffix(".xmind") ? String(typed.dropLast(6)) : typed
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        guard !name.isEmpty, name != ".", name != "..", name.rangeOfCharacter(from: invalid) == nil else {
            completion(CocoaError(.fileWriteInvalidFileName, userInfo: [
                NSLocalizedDescriptionKey: "请输入有效的文件名。"
            ]))
            return
        }
        if fileURL == nil {
            do {
                try saveNewFile(named: name)
                completion(nil)
            } catch { completion(error) }
            return
        }
        guard let original = fileURL, original.deletingPathExtension().lastPathComponent != name else {
            completion(nil)
            return
        }
        func finishRename(after saveError: Error?) {
            // AppKit must release any autosave access before the coordinated move.
            RunLoop.main.perform {
                self.performAsynchronousFileAccess { finishAccess in
                    var result = saveError ?? self.moveFile(toName: name)
                    if let error = result, Self.isWriteDenied(error) {
                        do {
                            // Attachments and read-only volumes can be opened without permission to rename their siblings.
                            // Switch to a complete, writable copy including unsaved edits and embedded assets.
                            try self.saveNewFile(named: name)
                            result = nil
                        } catch { result = error }
                    }
                    finishAccess()
                    completion(result)
                }
            }
        }
        if !FileManager.default.isWritableFile(atPath: original.deletingLastPathComponent().path) {
            finishRename(after: CocoaError(.fileWriteNoPermission))
        } else if isDocumentEdited { autosave(withImplicitCancellability: false, completionHandler: finishRename) }
        else { finishRename(after: nil) }
    }

    private static func isWriteDenied(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        for _ in 0..<8 {
            guard let item = current else { break }
            if item.domain == NSCocoaErrorDomain,
               [CocoaError.Code.fileWriteNoPermission.rawValue, CocoaError.Code.fileWriteVolumeReadOnly.rawValue].contains(item.code) { return true }
            if item.domain == NSPOSIXErrorDomain, [Int(EACCES), Int(EPERM), Int(EROFS)].contains(item.code) { return true }
            current = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private func saveNewFile(named name: String) throws {
        let folder = try Self.localLibrary()
        try writeNewFile(at: folder.appendingPathComponent(name).appendingPathExtension("xmind"))
    }

    func writeNewFile(at destination: URL) throws {
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else { throw Self.fileNameConflict() }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".save-" + UUID().uuidString)
        defer { try? files.removeItem(at: staging) }
        try data(ofType: Self.xmindType).write(to: staging, options: .withoutOverwriting)
        try files.moveItem(at: staging, to: destination)
        fileType = Self.xmindType
        fileURL = destination
        fileModificationDate = try? destination.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        autosavedContentsFileURL = nil
        updateChangeCount(.changeCleared)
        NSDocumentController.shared.noteNewRecentDocumentURL(destination)
        RecentDocuments.record(destination)
    }

    private static func fileNameConflict() -> CocoaError {
        CocoaError(.fileWriteFileExists, userInfo: [
            NSLocalizedDescriptionKey: "同一位置已有这个文件名，请换一个名称。"
        ])
    }

    private func moveFile(toName name: String) -> Error? {
        guard let original = fileURL else { return CocoaError(.fileNoSuchFile) }
        let suffix = original.pathExtension.isEmpty ? "xmind" : original.pathExtension
        let newURL = original.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(suffix)
        guard original.standardizedFileURL != newURL.standardizedFileURL else { return nil }
        guard !FileManager.default.fileExists(atPath: newURL.path) else {
            return Self.fileNameConflict()
        }
        let coordinator = NSFileCoordinator(filePresenter: self)
        var result: Error?
        var coordinationError: NSError?
        var movedURL: URL?
        coordinator.coordinate(writingItemAt: original, options: .forMoving, writingItemAt: newURL, options: [],
                               error: &coordinationError) { source, destination in
            do {
                coordinator.item(at: source, willMoveTo: destination)
                try FileManager.default.moveItem(at: source, to: destination)
                coordinator.item(at: source, didMoveTo: destination)
                movedURL = destination
            } catch {
                coordinator.item(at: source, didMoveTo: source)
                result = error
            }
        }
        if let movedURL {
            fileURL = movedURL
            NSDocumentController.shared.noteNewRecentDocumentURL(movedURL)
            RecentDocuments.record(movedURL, replacing: original)
        }
        return coordinationError ?? result
    }

    override func makeWindowControllers() {
        _ = attachEditor()
    }

    func attachEditor(reusing window: NSWindow? = nil) -> EditorController {
        let editor = EditorController(model: self, reusing: window)
        addWindowController(editor)
        if let location = mcpLocation,
           let index = workbook.sheets.firstIndex(where: { $0.id == location.sheetID }),
           workbook.topic(location.topicID, in: index) != nil {
            editor.focusMCPTopic(location.topicID, sheetID: location.sheetID)
        }
        mcpLocation = nil
        return editor
    }

    override func showWindows() {
        if windowControllers.isEmpty { makeWindowControllers() }
        if NSApp.activationPolicy() == .accessory { NSApp.setActivationPolicy(.regular) }
        super.showWindows()
    }

    override func canClose(withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?,
                           contextInfo: UnsafeMutableRawPointer?) {
        (windowControllers.first as? EditorController)?.commitPending()
        super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
    }

    func useExample() {
        workbook = .example
        mcpRevision += 1
        (windowControllers.first as? EditorController)?.refresh(reset: true)
    }

    func change(_ action: String, scope: ChangeScope = .document, _ edit: (inout Workbook) -> Bool) {
        var next = workbook
        guard edit(&next) else { return }
        if scope == .document, !next.embeddedAssets.isEmpty {
            let referenced = next.referencedAssets()
            next.embeddedAssets = next.embeddedAssets.filter { referenced.contains($0.key) }
        }
        replace(with: next, action: action, scope: scope)
    }

    private func replace(with next: Workbook, action: String, scope: ChangeScope) {
        let previous = workbook
        let ordinaryEdit = !history.isUndoing && !history.isRedoing
        if ordinaryEdit { history.beginUndoGrouping() }
        history.registerUndo(withTarget: self) { target in target.replace(with: previous, action: action, scope: scope) }
        history.setActionName(action)
        workbook = next
        mcpRevision += 1
        if ordinaryEdit { history.endUndoGrouping() }
        if history.isUndoing { updateChangeCount(.changeUndone) }
        else if history.isRedoing { updateChangeCount(.changeRedone) }
        else { updateChangeCount(.changeDone) }
        let editor = windowControllers.first as? EditorController
        switch scope {
        case .document: editor?.refresh()
        case .relationships: editor?.refreshRelationships()
        }
    }

    func image(for path: String) -> NSImage? {
        if let image = images.object(forKey: path as NSString) { return image }
        if missingImages.contains(path) { return nil }
        guard let data = workbook.embeddedAssets[path]?.data ?? container.imageData(at: path),
              let thumbnail = topicImageThumbnail(data, maxPixels: 512) else {
            if missingImages.count < 10_000 { missingImages.insert(path) }
            return nil
        }
        let image = NSImage(cgImage: thumbnail, size: CGSize(width: thumbnail.width, height: thumbnail.height))
        images.setObject(image, forKey: path as NSString, cost: thumbnail.bytesPerRow * thumbnail.height)
        return image
    }

    func assetData(at path: String) throws -> Data {
        if let inserted = workbook.embeddedAssets[path] { return inserted.data }
        guard let data = try container.attachmentData(at: path) else { throw MapFileError.invalidWorkbook }
        return data
    }

    func materializeAttachment(at path: String) throws -> URL {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { throw MapFileError.invalidWorkbook }
        let manager = FileManager.default
        let folder = openedAttachmentFolder ?? manager.temporaryDirectory.appendingPathComponent("墨枝附件-" + mapID(), isDirectory: true)
        let destination = folder.appendingPathComponent(mapID(), isDirectory: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        openedAttachmentFolder = folder
        let file = destination.appendingPathComponent(name)
        try assetData(at: path).write(to: file, options: .atomic)
        return file
    }
}

private final class EditorWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown].contains(event.type), attachedSheet == nil,
           let editor = windowController as? EditorController, let inspector = editor.surface.topicInspector,
           !inspector.bounds.contains(inspector.convert(event.locationInWindow, from: nil)),
           !editor.finishTopicInspector(accept: true, implicit: true) { return }
        if event.type == .leftMouseDown, event.clickCount == 2, attachedSheet == nil,
           let surface = contentView as? EditorSurface,
           surface.isBlankToolbar(at: event.locationInWindow),
           !hitsWindowButton(at: event.locationInWindow) {
            zoom(nil)
            return
        }
        super.sendEvent(event)
    }

    private func hitsWindowButton(at point: CGPoint) -> Bool {
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        return buttons.compactMap { standardWindowButton($0) }.contains { button in
            !button.isHiddenOrHasHiddenAncestor && button.bounds.contains(button.convert(point, from: nil))
        }
    }
}

final class EditorController: NSWindowController, MapCanvasDelegate, NSTableViewDataSource, NSTableViewDelegate,
                              NSSearchFieldDelegate, NSTextViewDelegate {
    private static let assetLoading = DispatchQueue(label: "local.qingmo.mozhi.asset-loading", qos: .userInitiated)
    private struct OutlineEntry: Equatable {
        let id: String
        let title: String
        let depth: Int
        let childCount: Int
        let folded: Bool
    }

    private weak var model: MindDocument?
    private let openExternalURL: (URL) -> Bool
    let surface = EditorSurface()
    private var sheetID = ""
    private var selectedID = ""
    private var selectedIDs: Set<String> = []
    private var expanded = Set<String>()
    private var branchColors: [String: Int] = [:]
    private var entries: [OutlineEntry] = []
    private var tabTitles: [String] = []
    private var dragStatus: String?
    private var selectionTip: String?
    private let layoutPicker = NSPopover()
    private var syncingOutline = false
    private var renamingFile = false
    private var pendingAssetImports = 0
    private var openingRecent: UUID?
    private var recentAfterNaming: URL?
    private var outlineDraft: (id: String, field: NSTextField, original: String)?
    private var tabDraftID: String?

    var sheetIndex: Int { model?.workbook.sheets.firstIndex { $0.id == sheetID } ?? 0 }
    var activeTopicID: String { selectedID }
    var activeTopicIDs: Set<String> { selectedIDs }
    var hasPendingManualEdit: Bool {
        surface.canvas.isEditing || outlineDraft != nil || tabDraftID != nil || surface.topicInspector != nil
            || !surface.documentNameField.isHidden || renamingFile || window?.attachedSheet != nil
    }

    init(model: MindDocument, reusing existingWindow: NSWindow? = nil,
         openExternalURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.openExternalURL = openExternalURL
        self.model = model
        let frame = CGRect(x: 0, y: 0, width: 1120, height: 700)
        let window = existingWindow ?? EditorWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        if existingWindow == nil {
            window.contentMinSize = CGSize(width: 810, height: 480)
            window.title = "未命名"
            window.backgroundColor = MapColors.chrome
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.tabbingMode = .disallowed
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true
        }
        super.init(window: window)
        window.contentView = surface
        if existingWindow == nil { window.center() }
        surface.canvas.delegate = self
        wireControls()
        refresh(reset: true)
        window.initialFirstResponder = surface.canvas
    }

    required init?(coder: NSCoder) { nil }

    override func synchronizeWindowTitleWithDocumentName() {
        super.synchronizeWindowTitleWithDocumentName()
        surface.recentSidebar?.setCurrent(model?.fileURL)
        surface.setDocumentName(model?.fileURL?.deletingPathExtension().lastPathComponent ?? window?.title ?? "未命名")
    }

    private func wireControls() {
        let buttons: [(NSControl, Selector)] = [
            (surface.outlineTab, #selector(showOutlineSidebar)), (surface.recentFiles, #selector(showRecentDocuments)),
            (surface.documentName, #selector(renameFile)),
            (surface.newFile, #selector(newFile)), (surface.openFile, #selector(openFile)),
            (surface.child, #selector(addChild)),
            (surface.sibling, #selector(addSibling)), (surface.relation, #selector(startRelationship)),
            (surface.summary, #selector(addSummary)), (surface.boundary, #selector(addBoundary)),
            (surface.insertContent, #selector(showInsertMenu)),
            (surface.layoutChoice, #selector(chooseLayout)), (surface.toggleOutline, #selector(toggleOutline)),
            (surface.toggleOutlineView, #selector(toggleOutlineView)),
            (surface.toggleAppearance, #selector(toggleNightMode)), (surface.share, #selector(showShareMenu)),
            (surface.tabPlus, #selector(addSheet)),
            (surface.zoomOut, #selector(zoomOut)), (surface.zoomIn, #selector(zoomIn)), (surface.fit, #selector(fit)),
            (surface.search, #selector(searchChanged))
        ]
        for (button, action) in buttons { button.target = self; button.action = action }
        surface.aiConnection.target = NSApp.delegate
        surface.aiConnection.action = #selector(MozhiDelegate.showAIConnectionMenu(_:))
        surface.search.delegate = self
        surface.documentNameField.delegate = self
        surface.tabNameField.delegate = self
        surface.outline.dataSource = self
        surface.outline.delegate = self
        surface.outline.target = self
        surface.outline.action = #selector(outlineClick)
        surface.outline.doubleAction = #selector(outlineDoubleClick)
        surface.outline.handleShortcut = { [weak self] event in self?.outlineShortcut(event) ?? false }
        surface.toggleOutline.activate(true)
        let context = NSMenu()
        context.addItem(actionItem("重命名当前画布", #selector(renameSheet)))
        context.addItem(actionItem("删除当前画布", #selector(deleteSheet)))
        surface.tabPlus.menu = context
    }

    func refresh(reset: Bool = false) {
        guard let model, model.workbook.sheets.indices.contains(sheetIndex) else { return }
        let sheet = model.workbook.sheets[sheetIndex]
        let openingSheet = reset || sheetID != sheet.id || surface.canvas.documentScene?.rootID != sheet.root.id
        sheetID = sheet.id
        let branches = sheet.root.children() + sheet.root.children("detached")
        var used = Set(branches.compactMap { branchColors[$0.id] })
        for (index, branch) in branches.enumerated() where branchColors[branch.id] == nil {
            let color = MapColors.branch.indices.first { !used.contains($0) } ?? index % MapColors.branch.count
            branchColors[branch.id] = color
            used.insert(color)
        }
        let scene = MapScene(sheet: sheet, expanded: expanded, branchColors: branchColors, image: model.image(for:))
        surface.canvas.replaceScene(scene, animated: !openingSheet)
        if openingSheet { seedSelection(sheet.root.id) }
        else {
            let hadSelection = !selectedIDs.isEmpty
            selectedIDs = selectedIDs.filter { scene.byID[$0] != nil }
            if !selectedIDs.contains(selectedID) {
                selectedID = scene.nodes.first { selectedIDs.contains($0.id) }?.id ?? ""
            }
            if selectedIDs.isEmpty && hadSelection { seedSelection(sheet.root.id) }
        }
        if let annotation = surface.canvas.selectedAnnotation {
            let present: Bool
            switch annotation {
            case .boundary: present = scene.boundaries.contains { $0.selection == annotation }
            case .relationship(let id): present = scene.relationships.contains { $0.id == id }
            }
            if !present { surface.canvas.selectedAnnotation = nil }
        }
        surface.canvas.selectedID = selectedID
        surface.canvas.selectedTopics = selectedIDs
        let layoutHelp = "更改导图布局 · \(scene.layout.title)"
        surface.layoutChoice.toolTip = layoutHelp
        surface.layoutChoice.setAccessibilityLabel(layoutHelp)
        refreshOutline()
        refreshTabs()
        surface.layoutSubtreeIfNeeded()
        if openingSheet { surface.canvas.centerOnRoot() }
        updateStatus()
    }

    func refreshRelationships() {
        guard let sheet = model?.workbook.sheets[sheetIndex], surface.canvas.scene?.rootID == sheet.root.id else {
            refresh()
            return
        }
        surface.canvas.replaceRelationships(sheet.relationships)
        if case .relationship(let id) = surface.canvas.selectedAnnotation,
           !sheet.relationships.contains(where: { $0.id == id }) {
            surface.canvas.selectedAnnotation = nil
        }
        surface.canvas.selectedID = selectedID
        surface.canvas.selectedTopics = selectedIDs
        syncOutlineSelection()
        updateStatus()
    }

    private func refreshTabs() {
        guard let sheets = model?.workbook.sheets else { return }
        defer { surface.selectTab(at: sheetIndex) }
        let newTitles = sheets.flatMap { [$0.id, $0.title] }
        guard newTitles != tabTitles else { return }
        tabTitles = newTitles
        surface.tabButtons = sheets.enumerated().map { index, sheet in
            let title = sheet.title.isEmpty ? "未命名画布" : sheet.title
            let tab = EditorButton(title, help: title)
            tab.cell?.lineBreakMode = .byTruncatingTail
            tab.tag = index
            tab.target = self
            tab.action = #selector(changeSheetFromButton)
            tab.doubleClickAction = #selector(renameTabFromButton(_:))
            let menu = NSMenu()
            let rename = actionItem("重命名画布", #selector(renameTab(_:)))
            rename.representedObject = sheet.id
            let remove = actionItem("删除画布", #selector(deleteTab(_:)))
            remove.representedObject = sheet.id
            menu.addItem(rename)
            menu.addItem(remove)
            tab.menu = menu
            return tab
        }
    }

    private func refreshOutline() {
        guard let root = model?.workbook.sheets[sheetIndex].root else { return }
        let query = surface.search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [OutlineEntry] = []
        var total = 0
        func collect(_ topic: MapObject, depth: Int, visible: Bool) {
            total += 1
            let group = topic.children() + topic.children("summary")
            let detached = topic.children("detached")
            let folded = topic.isFolded && !expanded.contains(topic.id)
            if (query.isEmpty && visible) || (!query.isEmpty
                && (topic.displayTitle.localizedCaseInsensitiveContains(query) || topic.labels.contains(where: {
                    $0.localizedCaseInsensitiveContains(query)
                }))) {
                let indent = query.isEmpty || surface.isOutlineMode ? depth : min(depth, 2)
                rows.append(OutlineEntry(id: topic.id, title: topic.displayTitle, depth: indent,
                                         childCount: group.count, folded: folded))
            }
            for child in group { collect(child, depth: depth + 1, visible: visible && !folded) }
            for child in detached { collect(child, depth: depth + 1, visible: visible) }
        }
        collect(root, depth: 0, visible: true)
        surface.outlineCount.stringValue = query.isEmpty ? "\(total) 个主题" : "\(rows.count) 个结果"
        syncingOutline = true
        if entries != rows {
            finishOutlineTitle(accept: false, focusOutline: false)
            entries = rows
            surface.outline.reloadData()
            surface.needsLayout = true
        }
        syncOutlineSelection()
        syncingOutline = false
    }

    private func syncOutlineSelection(reveal: Bool = true) {
        let prior = syncingOutline
        syncingOutline = true
        defer { syncingOutline = prior }
        let indexes = IndexSet(entries.indices.filter { selectedIDs.contains(entries[$0].id) })
        guard !indexes.isEmpty else {
            surface.outline.deselectAll(nil)
            return
        }
        if surface.outline.selectedRowIndexes != indexes {
            surface.outline.selectRowIndexes(indexes, byExtendingSelection: false)
        }
        if reveal, let primary = entries.firstIndex(where: { $0.id == selectedID }) { surface.outline.scrollRowToVisible(primary) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        OutlineSelectionRow()
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard surface.isOutlineMode, entries.indices.contains(row) else { return tableView.rowHeight }
        let entry = entries[row]
        return OutlineTopicCell.rowHeight(title: entry.title, depth: entry.depth,
                                         width: tableView.tableColumns.first?.width ?? tableView.bounds.width)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        let cell = (tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("topic"), owner: self) as? OutlineTopicCell)
            ?? OutlineTopicCell()
        cell.show(title: entry.title, depth: entry.depth, childCount: entry.childCount,
                  folded: entry.folded, reading: surface.isOutlineMode)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncingOutline else { return }
        let indexes = surface.outline.selectedRowIndexes.filter { entries.indices.contains($0) }
        if indexes.count == 1, let index = indexes.first {
            selectFromOutline(entries[index].id)
        } else {
            canvasSelectionChanged(Set(indexes.map { entries[$0].id }), primary: nil)
        }
    }

    @objc private func outlineClick() {
        guard entries.indices.contains(surface.outline.clickedRow) else { return }
        let point = surface.outline.convert(NSApp.currentEvent?.locationInWindow ?? .zero, from: nil)
        let entry = entries[surface.outline.clickedRow]
        let disclosureX = OutlineTopicCell.markerX(depth: entry.depth, reading: surface.isOutlineMode)
        if entry.childCount > 0 && point.x >= disclosureX - 3 && point.x <= disclosureX + 15 {
            selectFromOutline(entry.id)
            canvasPerformed(.fold)
        } else if surface.outline.selectedRowIndexes.count == 1 {
            selectFromOutline(entry.id)
        }
    }

    @objc private func outlineDoubleClick() {
        guard entries.indices.contains(surface.outline.clickedRow) else { return }
        if surface.isOutlineMode {
            let entry = entries[surface.outline.clickedRow]
            let marker = OutlineTopicCell.markerX(depth: entry.depth, reading: true)
            let point = surface.outline.convert(NSApp.currentEvent?.locationInWindow ?? .zero, from: nil)
            if entry.childCount == 0 || point.x > marker + 15 { renameTopic() }
        } else {
            surface.canvas.beginEditing(selectedID)
        }
    }

    private func outlineShortcut(_ event: NSEvent) -> Bool {
        guard surface.isOutlineMode, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 48 where !shift: addChild()
        case 36, 76: if shift { renameTopic() } else { addSibling() }
        case 49: renameTopic()
        case 51, 117: deleteTopic()
        default: return false
        }
        return true
    }

    private func beginOutlineTitle() {
        finishOutlineTitle(accept: true)
        guard let row = entries.firstIndex(where: { $0.id == selectedID }),
              let title = model?.workbook.topic(selectedID, in: sheetIndex)?.title else { return }
        surface.outline.scrollRowToVisible(row)
        guard let cell = surface.outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? OutlineTopicCell else { return }
        let field = cell.heading
        outlineDraft = (selectedID, field, field.stringValue)
        field.stringValue = title
        field.isEditable = true
        field.isSelectable = true
        field.delegate = self
        field.selectText(nil)
    }

    private func finishOutlineTitle(accept: Bool, focusOutline: Bool = true) {
        guard let draft = outlineDraft else { return }
        outlineDraft = nil
        let text = (draft.field.currentEditor() as? NSTextView)?.string ?? draft.field.stringValue
        draft.field.delegate = nil
        if focusOutline { window?.makeFirstResponder(surface.outline) }
        draft.field.isEditable = false
        draft.field.isSelectable = false
        draft.field.stringValue = draft.original
        if accept { canvasRename(draft.id, to: text) }
    }

    @objc private func searchChanged() { refreshOutline() }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === outlineDraft?.field { finishOutlineTitle(accept: true, focusOutline: false) }
        else if field === surface.tabNameField { finishTabName(accept: true, restoreFocus: false) }
        else if field === surface.documentNameField {
            finishFileName(accept: true, focusCanvas: false)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if control === outlineDraft?.field {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                finishOutlineTitle(accept: true)
            case #selector(NSResponder.insertTab(_:)):
                finishOutlineTitle(accept: true)
                addChild()
            case #selector(NSResponder.cancelOperation(_:)):
                finishOutlineTitle(accept: false)
            default: return false
            }
            return true
        }
        if control === surface.documentNameField {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                finishFileName(accept: true)
            case #selector(NSResponder.cancelOperation(_:)):
                finishFileName(accept: false)
            default: return false
            }
            return true
        }
        if control === surface.tabNameField {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                finishTabName(accept: true)
            case #selector(NSResponder.cancelOperation(_:)):
                finishTabName(accept: false)
            default: return false
            }
            return true
        }
        guard control == surface.search else { return false }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if let first = entries.first {
                selectFromOutline(first.id)
                window?.makeFirstResponder(surface.editingSurface)
            }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            surface.search.stringValue = ""
            refreshOutline()
            window?.makeFirstResponder(surface.editingSurface)
            return true
        }
        return false
    }

    private func selectFromOutline(_ id: String) {
        revealTopicPaths([id])
        canvasSelected(id)
        if !surface.isOutlineMode { surface.canvas.reveal(id) }
    }

    func focusMCPTopic(_ topicID: String, sheetID: String) {
        surface.canvas.endLinking()
        switchSheet(to: sheetID, commitEdits: false)
        selectFromOutline(topicID)
    }

    private func revealTopicPaths(_ ids: [String]) {
        guard let model else { return }
        let previous = expanded
        for id in ids where surface.canvas.scene?.byID[id] == nil {
            expanded.formUnion(model.workbook.foldedAncestors(of: id, in: sheetIndex))
        }
        if expanded != previous { refresh() }
    }

    func canvasSelected(_ id: String) {
        guard surface.canvas.scene?.byID[id] != nil else { return }
        if surface.canvas.chooseLinkTopic(id) { return }
        canvasSelectionChanged([id], primary: id)
    }

    func canvasHovered(_ id: String) {
        surface.canvas.selectedAnnotation = nil
        selectionTip = nil
        adoptSelection([id], primary: id, revealInOutline: false)
    }

    private func seedSelection(_ id: String) {
        selectedID = id
        selectedIDs = id.isEmpty ? [] : [id]
        surface.canvas.clearImageSelection()
        surface.canvas.selectedAnnotation = nil
    }

    func canvasSelectionChanged(_ ids: Set<String>, primary: String?) {
        surface.canvas.endLinking()
        surface.canvas.clearImageSelection()
        surface.canvas.selectedAnnotation = nil
        selectionTip = nil
        adoptSelection(ids, primary: primary)
    }

    private func adoptSelection(_ ids: Set<String>, primary: String?, revealInOutline: Bool = true) {
        let visible = ids.filter { surface.canvas.scene?.byID[$0] != nil }
        let next = primary.flatMap { visible.contains($0) ? $0 : nil }
            ?? (visible.contains(selectedID) ? selectedID : surface.canvas.scene?.nodes.first { visible.contains($0.id) }?.id)
            ?? ""
        if selectedID != next || selectedIDs != visible {
            selectedID = next
            selectedIDs = visible
            surface.canvas.selectedID = next
            surface.canvas.selectedTopics = visible
            syncOutlineSelection(reveal: revealInOutline)
        }
        updateStatus()
    }

    func canvasAnnotationChanged(_ annotation: CanvasAnnotation?) {
        selectionTip = nil
        if annotation != nil {
            surface.canvas.endLinking()
            adoptSelection([], primary: nil)
        } else {
            updateStatus()
        }
    }

    func canvasPreviewTitle(_ id: String, text: String, in scene: MapScene) -> MapScene? {
        guard let model, model.workbook.sheets.indices.contains(sheetIndex) else { return nil }
        return scene.resizingTitle(of: id, to: text, in: model.workbook.sheets[sheetIndex],
                                   expanded: expanded, image: model.image(for:))
    }

    func canvasPreviewImageSize(_ id: String, size: CGSize, in scene: MapScene) -> MapScene? {
        guard let model, model.workbook.sheets.indices.contains(sheetIndex) else { return nil }
        return scene.resizingImage(of: id, to: size, in: model.workbook.sheets[sheetIndex],
                                   expanded: expanded, image: model.image(for:))
    }

    func canvasResizeImage(_ id: String, to size: CGSize) {
        let index = sheetIndex
        model?.change("调整图片大小") { workbook in
            guard let topic = workbook.topic(id, in: index), let current = topic["image"] as? MapObject,
                  let resized = topic.imageRecord(resizedTo: size) else { return false }
            if (current["width"] as? Double) == Double(size.width) &&
                (current["height"] as? Double) == Double(size.height) { return false }
            workbook.edit(id, in: index) { $0["image"] = resized }
            return true
        }
    }

    func canvasRename(_ id: String, to text: String) {
        let index = sheetIndex
        model?.change("编辑主题") { workbook in
            guard workbook.topic(id, in: index)?.title != text else { return false }
            workbook.edit(id, in: index) { $0["title"] = text }
            return true
        }
    }

    func canvasPerformed(_ action: MapAction) {
        guard let model else { return }
        finishOutlineTitle(accept: true)
        if action != .relation { surface.canvas.endLinking() }
        let index = sheetIndex
        let id = selectedID.isEmpty ? model.workbook.sheets[index].root.id : selectedID
        switch action {
        case .child: insert(sibling: false)
        case .sibling: insert(sibling: true)
        case .delete:
            surface.canvas.finishEditing()
            if let image = surface.canvas.selectedImageID {
                removeImage(from: image)
            } else if let annotation = surface.canvas.selectedAnnotation {
                deleteAnnotation(annotation)
            } else if !selectedIDs.isEmpty {
                let chosen = selectedIDs
                model.change("删除主题") { workbook in
                    let parents = chosen.sorted().compactMap { workbook.remove($0, in: index) }
                    guard !parents.isEmpty else { return false }
                    let parent = parents.first { workbook.topic($0, in: index) != nil }
                    seedSelection(parent ?? workbook.sheets[index].root.id)
                    return true
                }
            }
        case .fold:
            guard let topic = model.workbook.topic(id, in: index),
                  !topic.children().isEmpty || !topic.children("summary").isEmpty else { return }
            let wasTemporarilyExpanded = expanded.remove(id) != nil
            if wasTemporarilyExpanded { refresh(); return }
            model.change("折叠或展开主题") { workbook in
                workbook.edit(id, in: index) { $0["branch"] = topic.isFolded ? nil : "folded" }
                return true
            }
        case .undo: model.history.undo()
        case .redo: model.history.redo()
        case .copy, .cut:
            guard let scene = surface.canvas.scene, !selectedIDs.isEmpty else { return }
            let selected = scene.nodes.filter { node in
                guard selectedIDs.contains(node.id) else { return false }
                var parent = node.parent
                while let id = parent {
                    if selectedIDs.contains(id) { return false }
                    parent = scene.byID[id]?.parent
                }
                return true
            }
            let text = selected.map { Workbook.outlineText($0.topic) }.joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            if action == .cut { canvasPerformed(.delete) }
        case .paste:
            let pasteboard = NSPasteboard.general
            let files = localFileURLs(from: pasteboard)
            if !files.isEmpty {
                canvasImportFiles(files, topic: id, at: nil)
                return
            }
            let clipboardText = pasteboard.string(forType: .string)
            if clipboardText?.isEmpty != false, let picture = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
                queueAssets(sheet: sheetID, parent: id, at: nil) { [try ImportedAsset.clipboardImage(picture)] }
                return
            }
            guard let text = clipboardText,
                  let path = model.workbook.path(to: id, in: index),
                  path.count < 191 else { return }
            let topics = Workbook.pasteTopics(text, maxDepth: 190 - path.count)
            guard let first = topics.first else { return }
            model.change("粘贴大纲") { workbook in
                workbook.insert(topics, after: id, in: index, sibling: false)
                seedSelection(first.id)
                return true
            }
            surface.canvas.reveal(selectedID)
        case .relation: startRelationship()
        case .summary: addSummary()
        case .boundary: addBoundary()
        }
    }

    func canvasCanMove(_ id: String, onto target: String, placement: Workbook.DropPlacement) -> Bool {
        model?.workbook.canMove(id, to: target, placement: placement, in: sheetIndex) == true
    }

    func canvasMoved(_ id: String, onto target: String, placement: Workbook.DropPlacement, rootSide: Workbook.RootSide? = nil) {
        let index = sheetIndex
        model?.change("移动主题") { $0.move(id, to: target, placement: placement, in: index, rootSide: rootSide) }
    }

    func canvasCanFloat(_ id: String) -> Bool {
        model?.workbook.canFloat(id, in: sheetIndex) == true
    }

    func canvasFloated(_ id: String, to position: CGPoint) {
        if branchColors[id] == nil { branchColors[id] = surface.canvas.scene?.byID[id]?.color }
        let index = sheetIndex
        model?.change("移动自由主题") { $0.moveToCanvas(id, x: position.x, y: position.y, in: index) }
    }

    func canvasCreatedTopic(at position: CGPoint) {
        createDetached(at: position)
    }

    @objc private func showInsertMenu() {
        let menu = NSMenu()
        TopicInsert.addItems(to: menu, target: self, action: #selector(insertTopicDetail(_:)))
        menu.addItem(.separator())
        menu.addItem(actionItem("插入图片…", #selector(insertImages)))
        menu.addItem(actionItem("插入文件…", #selector(insertFiles)))
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: surface.insertContent.bounds.maxY + 3), in: surface.insertContent)
    }

    @objc func insertImages() { chooseAssetFiles(.image) }
    @objc func insertFiles() { chooseAssetFiles(.file) }

    private func chooseAssetFiles(_ kind: AssetInsertionKind) {
        guard let window, window.attachedSheet == nil, let model else { return }
        commitPending()
        let sheet = sheetID
        let parent = selectedID.isEmpty ? model.workbook.sheets[sheetIndex].root.id : selectedID
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "插入"
        if kind == .image { panel.allowedContentTypes = [.image] }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            let files = panel.urls
            self?.queueAssets(sheet: sheet, parent: parent, at: nil) { try files.map { try ImportedAsset.read($0, as: kind) } }
        }
    }

    func canvasImportFiles(_ urls: [URL], topic: String?, at position: CGPoint?) {
        guard !urls.isEmpty else { return }
        commitPending()
        queueAssets(sheet: sheetID, parent: topic, at: position) { try urls.map { try ImportedAsset.read($0, as: .automatic) } }
    }

    private func queueAssets(sheet: String, parent: String?, at point: CGPoint?, load: @escaping () throws -> [ImportedAsset]) {
        pendingAssetImports += 1
        selectionTip = "正在插入…"
        updateStatus()
        Self.assetLoading.async { [weak self] in
            let result = Result(catching: load)
            RunLoop.main.perform { [weak self] in
                guard let self else { return }
                self.pendingAssetImports -= 1
                guard self.window?.isVisible == true else { return }
                switch result {
                case .success(let assets): self.applyAssets(assets, sheet: sheet, parent: parent, at: point)
                case .failure(let error): self.reportError(error)
                }
            }
        }
    }

    private func applyAssets(_ assets: [ImportedAsset], sheet: String, parent: String?, at point: CGPoint?) {
        guard let model, let index = model.workbook.sheets.firstIndex(where: { $0.id == sheet }) else { return }
        if let parent, model.workbook.topic(parent, in: index) == nil {
            selectionTip = "原主题已被删除，插入已取消"
            updateStatus()
            return
        }
        selectionTip = nil
        let action = assets.allSatisfy { $0.imageSize != nil } ? "插入图片" : "插入文件"
        model.change(action) { workbook in
            let root = workbook.sheets[index].root
            var added: [MapObject] = []
            var chosen: String?
            var nextY = (point?.y ?? 0) - 19
            let existing = parent.flatMap { workbook.topic($0, in: index) }
            var useParentForImage = existing != nil && existing?["image"] == nil
            for asset in assets {
                workbook.embeddedAssets[asset.path] = asset.asset
                if let record = asset.imageRecord, let parent, useParentForImage {
                    workbook.edit(parent, in: index) { $0["image"] = record }
                    useParentForImage = false
                    chosen = parent
                    continue
                }
                let imageTitle = (asset.name as NSString).deletingPathExtension
                var topic = newTopic(asset.imageRecord == nil || imageTitle.isEmpty ? asset.name : imageTitle)
                if let record = asset.imageRecord { topic["image"] = record }
                else { topic["href"] = "xap:" + asset.path }
                if parent == nil, let point {
                    topic["position"] = ["x": Double(point.x - 48), "y": Double(nextY)]
                    nextY += (asset.imageSize?.height ?? 0) + 66
                }
                added.append(topic)
            }
            if !added.isEmpty {
                if parent == nil, point != nil {
                    workbook.edit(root.id, in: index) { $0.setChildren(root.children("detached") + added, group: "detached") }
                    chosen = added.first?.id
                } else {
                    let anchor = parent ?? root.id
                    workbook.insert(added, after: anchor, in: index, sibling: false)
                    if let first = added.first, workbook.path(to: first.id, in: index) != nil { chosen = first.id }
                }
            }
            guard let chosen else { return false }
            if sheet == sheetID { seedSelection(chosen) }
            return true
        }
        if sheet == sheetID, !surface.isOutlineMode { surface.canvas.reveal(selectedID) }
        updateStatus()
    }

    func canvasDragHint(_ hint: String?) {
        dragStatus = hint
        updateStatus()
    }

    func canvasZoomChanged(_ zoom: CGFloat) {
        if surface.topicInspector != nil { surface.needsLayout = true }
        surface.zoomLabel.stringValue = "\(Int((zoom * 100).rounded()))%"
        updateStatus()
    }

    func canvasMenu(for id: String) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(actionItem("编辑主题名称", #selector(renameTopic)))
        menu.addItem(actionItem("添加子主题", #selector(addChild)))
        menu.addItem(actionItem("添加同级主题", #selector(addSibling)))
        menu.addItem(actionItem("添加自由主题", #selector(addDetached)))
        menu.addItem(.separator())
        menu.addItem(actionItem("折叠或展开分支", #selector(foldTopic)))
        menu.addItem(actionItem("添加概要", #selector(addSummary)))
        menu.addItem(actionItem("添加外框", #selector(addBoundary)))
        menu.addItem(actionItem("添加关联线", #selector(startRelationship)))
        if let model {
            if let topic = model.workbook.topic(id, in: sheetIndex) {
                menu.addItem(.separator())
                TopicInsert.addItems(to: menu, target: self, action: #selector(insertTopicDetail(_:)), topicID: id)
                if TopicLink.canOpen(topic.link) {
                    let link = actionItem("打开链接", #selector(openLink(_:)))
                    link.representedObject = id
                    menu.addItem(link)
                    let remove = actionItem("移除链接", #selector(removeTopicLink(_:)))
                    remove.representedObject = id
                    menu.addItem(remove)
                } else if topic.attachmentPath != nil {
                    for (title, selector) in [("打开附件", #selector(openAttachment(_:))), ("导出附件…", #selector(exportAttachment(_:)))] {
                        let attachment = actionItem(title, selector)
                        attachment.representedObject = id
                        menu.addItem(attachment)
                    }
                }
                if topic.imagePath != nil {
                    let remove = actionItem("移除图片", #selector(removeTopicImage(_:)))
                    remove.representedObject = id
                    menu.addItem(remove)
                }
            }
            let relations = model.workbook.sheets[sheetIndex].relationships.filter {
                ($0["end1Id"] as? String) == id || ($0["end2Id"] as? String) == id
            }
            if !relations.isEmpty {
                let parent = NSMenuItem(title: "已有的关联线", action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                for relation in relations {
                    let other = (relation["end1Id"] as? String) == id ? relation["end2Id"] : relation["end1Id"]
                    let title = model.workbook.topic(other as? String ?? "", in: sheetIndex)?.displayTitle ?? "主题"
                    let edit = actionItem("编辑与「\(title)」的关联文字", #selector(renameRelation(_:)))
                    let remove = actionItem("删除与「\(title)」的关联", #selector(removeRelation(_:)))
                    edit.representedObject = relation.id
                    remove.representedObject = relation.id
                    submenu.addItem(edit)
                    submenu.addItem(remove)
                }
                menu.setSubmenu(submenu, for: parent)
                menu.addItem(parent)
            }
        }
        if model?.workbook.sheets[sheetIndex].root.id != id {
            menu.addItem(.separator())
            menu.addItem(actionItem("删除主题", #selector(deleteTopic)))
        }
        return menu
    }

    func canvasBlankMenu(at position: CGPoint) -> NSMenu {
        let menu = NSMenu()
        let add = actionItem("在这里添加自由主题", #selector(addDetachedFromMenu(_:)))
        add.representedObject = NSValue(point: position)
        menu.addItem(add)
        menu.addItem(actionItem("适应画布", #selector(fit)))
        return menu
    }

    func canvasMenu(for annotation: CanvasAnnotation) -> NSMenu {
        let menu = NSMenu()
        let label: String
        switch annotation {
        case .boundary: label = "外框"
        case .relationship: label = "关联线"
        }
        menu.addItem(actionItem("编辑\(label)名称", #selector(editSelectedAnnotation)))
        menu.addItem(actionItem("删除\(label)", #selector(deleteSelectedAnnotation)))
        return menu
    }

    private func selectedSpan() -> Workbook.AnnotationSpan? {
        if let span = model?.workbook.annotationSpan(for: selectedIDs, in: sheetIndex) { return span }
        selectionTip = "请选择同一父主题下的连续主题"
        updateStatus()
        return nil
    }

    @objc func addSummary() {
        surface.canvas.endLinking()
        commitPending()
        guard let span = selectedSpan() else { return }
        let index = sheetIndex
        model?.change("添加概要") { workbook in
            seedSelection(workbook.addSummary(span, in: index))
            return true
        }
        surface.canvas.reveal(selectedID)
    }

    @objc func addBoundary() {
        surface.canvas.endLinking()
        commitPending()
        guard let model, let span = selectedSpan() else { return }
        if surface.isOutlineMode { toggleOutlineView() }
        let index = sheetIndex
        model.change("添加外框") { workbook in
            let id = workbook.addBoundary(span, in: index)
            seedSelection("")
            surface.canvas.selectedAnnotation = .boundary(id: id, owner: span.parentID)
            return true
        }
        if let annotation = surface.canvas.selectedAnnotation {
            surface.canvas.beginEditingBoundary(annotation)
        }
    }

    @objc private func editSelectedAnnotation() {
        if let annotation = surface.canvas.selectedAnnotation { canvasEditAnnotation(annotation) }
    }

    @objc private func deleteSelectedAnnotation() {
        if let annotation = surface.canvas.selectedAnnotation { deleteAnnotation(annotation) }
    }

    func canvasEditAnnotation(_ annotation: CanvasAnnotation) {
        switch annotation {
        case .relationship(let id):
            editRelationshipTitle(id)
        case .boundary:
            surface.canvas.beginEditingBoundary(annotation)
        }
    }

    func canvasRenameBoundary(_ annotation: CanvasAnnotation, to text: String) {
        guard case .boundary(let id, let owner) = annotation else { return }
        let index = sheetIndex
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        model?.change("编辑外框名称") { workbook in
            guard let topic = workbook.topic(owner, in: index),
                  var records = topic["boundaries"] as? [MapObject],
                  let item = records.firstIndex(where: { $0.id == id }), records[item].title != name else { return false }
            records[item]["title"] = name
            workbook.edit(owner, in: index) { $0["boundaries"] = records }
            return true
        }
    }

    private func deleteAnnotation(_ annotation: CanvasAnnotation) {
        let index = sheetIndex
        switch annotation {
        case .relationship(let id):
            deleteRelationship(id)
        case .boundary(let id, let owner):
            model?.change("删除外框") { workbook in
                guard let topic = workbook.topic(owner, in: index),
                      let records = topic["boundaries"] as? [MapObject], records.contains(where: { $0.id == id }) else { return false }
                let kept = records.filter { $0.id != id }
                workbook.edit(owner, in: index) { $0["boundaries"] = kept.isEmpty ? nil : kept }
                return true
            }
        }
    }

    func canvasShapeRelationship(_ id: String, controls: RelationshipControls) {
        let index = sheetIndex
        let coordinates = [controls.first.x, controls.first.y, controls.second.x, controls.second.y]
        guard coordinates.allSatisfy({ $0.isFinite && abs($0) < 100_000 }) else { return }
        model?.change("调整关联线", scope: .relationships) { workbook in
            var links = workbook.sheets[index].relationships
            guard let match = links.firstIndex(where: { $0.id == id }) else { return false }
            if RelationshipControls.point(in: links[match], at: 0) == controls.first &&
                RelationshipControls.point(in: links[match], at: 1) == controls.second { return false }
            links[match]["controlPoints"] = controls.data
            workbook.sheets[index]["relationships"] = links
            return true
        }
    }

    private func insert(sibling: Bool) {
        guard let model else { return }
        surface.canvas.endLinking()
        surface.canvas.finishEditing()
        finishOutlineTitle(accept: true)
        let id = selectedID.isEmpty ? model.workbook.sheets[sheetIndex].root.id : selectedID
        let index = sheetIndex
        guard let path = model.workbook.path(to: id, in: index), sibling || path.count < 191 else { NSSound.beep(); return }
        let root = model.workbook.sheets[index].root
        let siblings = path.isEmpty || !sibling
            ? model.workbook.topic(id, in: index)?.children() ?? []
            : path.dropLast().reduce(root) { $0.children($1.group)[$1.index] }.children(path.last?.group ?? "attached")
        let prefix: String
        if sibling && path.last?.group == "detached" { prefix = "自由主题" }
        else if path.isEmpty || (sibling && path.count == 1) { prefix = "分支主题" }
        else { prefix = "子主题" }
        var topic = newTopic(nextTitle(prefix, among: siblings))
        if sibling && path.count == 1 && path.last?.group == "detached",
           let current = surface.canvas.scene?.byID[id]?.rect {
            topic["position"] = ["x": Double(current.minX), "y": Double(current.maxY + 16)]
        }
        model.change("新增主题") { workbook in
            workbook.insert([topic], after: id, in: index, sibling: sibling)
            guard workbook.path(to: topic.id, in: index) != nil else { return false }
            seedSelection(topic.id)
            return true
        }
        window?.makeFirstResponder(surface.editingSurface)
        if !surface.isOutlineMode { surface.canvas.reveal(topic.id) }
    }

    private func nextTitle(_ prefix: String, among topics: [MapObject]) -> String {
        let used = Set(topics.map(\.title))
        var index = 1
        while used.contains("\(prefix) \(index)") { index += 1 }
        return "\(prefix) \(index)"
    }

    func commitPending() {
        surface.canvas.finishEditing()
        finishOutlineTitle(accept: true)
        finishTabName(accept: true, restoreFocus: false)
        _ = finishTopicInspector(accept: true, implicit: true)
        finishFileName(accept: true, focusCanvas: false)
        window?.makeFirstResponder(surface.editingSurface)
    }

    @objc func insertTopicDetail(_ sender: NSMenuItem) {
        guard let kind = TopicInsert(rawValue: sender.tag), let model else { return }
        let id = sender.representedObject as? String ?? (selectedID.isEmpty ? model.workbook.sheets[sheetIndex].root.id : selectedID)
        showTopicInspector(kind, id: id)
    }

    func showTopicInspector(_ kind: TopicInsert, id: String) {
        guard let model, let window, window.attachedSheet == nil,
              finishTopicInspector(accept: true, implicit: true) else { return }
        commitPending()
        guard let topic = model.workbook.topic(id, in: sheetIndex) else { return }
        selectFromOutline(id)
        if kind == .file || kind == .folder {
            let targetSheet = sheetID
            let panel = NSOpenPanel()
            panel.canChooseDirectories = kind == .folder
            panel.canChooseFiles = kind == .file
            panel.allowsMultipleSelection = false
            panel.prompt = "添加链接"
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                let file = URL(fileURLWithPath: url.path, isDirectory: kind == .folder)
                self?.setTopicLink(file.absoluteString, topic: id, sheet: targetSheet)
            }
            return
        }
        let inspector = TopicInspector(kind: kind, topic: topic, sheetID: sheetID, workbook: model.workbook)
        inspector.note.openLink = openExternalURL
        inspector.onFinish = { [weak self] accept in _ = self?.finishTopicInspector(accept: accept) }
        surface.topicInspector = inspector
        surface.layoutSubtreeIfNeeded()
        inspector.focus()
    }

    @discardableResult
    func finishTopicInspector(accept: Bool, implicit: Bool = false) -> Bool {
        guard let panel = surface.topicInspector else { return true }
        // A topic search has no pending change until a destination is selected.
        let saving = accept && !(implicit && panel.kind == .topic && panel.href == nil)
        if saving && !panel.validate() { return false }
        if saving && panel.note.hasMarkedText() { panel.note.unmarkText() }
        let href = panel.href
        let labels = panel.kind == .labels ? panel.labels : []
        surface.topicInspector = nil
        window?.makeFirstResponder(surface.editingSurface)
        guard saving, let model, let index = model.workbook.sheets.firstIndex(where: { $0.id == panel.sheetID }),
              let old = model.workbook.topic(panel.topicID, in: index) else { return true }
        switch panel.kind {
        case .note where panel.noteChanged:
            let notes = TopicNotes.record(panel.note.attributedString(), previous: old["notes"] as? MapObject)
            model.change("编辑笔记") { book in
                book.edit(panel.topicID, in: index) { $0["notes"] = notes }
                return true
            }
        case .labels where labels != old.labels:
            model.change("编辑标签") { book in
                book.edit(panel.topicID, in: index) { $0["labels"] = labels.isEmpty ? nil : labels }
                return true
            }
        case .web, .topic:
            if let href { setTopicLink(href, topic: panel.topicID, sheet: panel.sheetID) }
        default: break
        }
        return true
    }

    func setTopicLink(_ href: String, topic id: String, sheet: String) {
        guard let model, let index = model.workbook.sheets.firstIndex(where: { $0.id == sheet }),
              let topic = model.workbook.topic(id, in: index), topic.link != href else { return }
        model.change(href.isEmpty ? "移除链接" : "设置主题链接") { book in
            let changed = book.setLink(href, on: id, in: index)
            if !changed { selectionTip = "主题层级已满，无法为原附件保留子主题"; updateStatus() }
            return changed
        }
    }

    @objc private func removeTopicLink(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { setTopicLink("", topic: id, sheet: sheetID) }
    }

    func canvasConnect(from source: String, to target: String) {
        addRelationship(from: source, to: target)
    }

    func canvasLinkModeChanged() { updateStatus() }

    private func addRelationship(from: String, to: String) {
        let index = sheetIndex
        guard from != to, let model, let scene = surface.canvas.scene,
              scene.byID[from] != nil, scene.byID[to] != nil else { return }
        let records = model.workbook.sheets[index].relationships
        if let existing = records.first(where: {
            (($0["end1Id"] as? String) == from && ($0["end2Id"] as? String) == to)
            || (($0["end1Id"] as? String) == to && ($0["end2Id"] as? String) == from)
        }) {
            surface.canvas.selectedAnnotation = .relationship(existing.id)
            adoptSelection([], primary: nil)
            return
        }
        model.change("添加关联线", scope: .relationships) { workbook in
            let id = mapID()
            let link: MapObject = ["id": id, "class": "relationship", "end1Id": from, "end2Id": to, "title": ""]
            workbook.sheets[index]["relationships"] = records + [link]
            seedSelection("")
            surface.canvas.selectedAnnotation = .relationship(id)
            return true
        }
    }

    private func switchSheet(to id: String, commitEdits: Bool = true) {
        guard id != sheetID, model?.workbook.sheets.contains(where: { $0.id == id }) == true else { return }
        if commitEdits { commitPending() }
        sheetID = id
        seedSelection("")
        expanded.removeAll()
        selectionTip = nil
        surface.search.stringValue = ""
        surface.canvas.endLinking()
        refresh(reset: true)
    }

    private func updateStatus() {
        surface.relation.activate(surface.canvas.isLinking)
        let previous = surface.status.stringValue
        if let dragStatus {
            surface.status.stringValue = dragStatus
        } else if !surface.documentNameField.isHidden {
            surface.status.stringValue = selectionTip ?? "回车保存文件名 · Esc 取消"
        } else if !surface.tabNameField.isHidden {
            surface.status.stringValue = "回车保存画布名称 · Esc 取消"
        } else if surface.canvas.isLinking {
            surface.status.stringValue = surface.canvas.relationStart == nil
                ? "点击或拖动关联线的起点 · Esc 取消"
                : "点击另一端，或从起点拖向目标 · Esc 取消"
        } else if let selectionTip {
            surface.status.stringValue = selectionTip
        } else if let annotation = surface.canvas.selectedAnnotation {
            switch annotation {
            case .boundary: surface.status.stringValue = "双击标签或按 Return 编辑名称 · Delete 删除"
            case .relationship: surface.status.stringValue = "拖动曲线或控制点 · 双击或按 Return 命名"
            }
        } else if selectedIDs.count > 1 {
            surface.status.stringValue = "已选中 \(selectedIDs.count) 个主题"
        } else if surface.isOutlineMode {
            surface.status.stringValue = "双击编辑   Tab 添加子主题   ⌘3 返回导图视图"
        } else if model?.container.isLegacy == true {
            surface.status.stringValue = "XMind 8 文件"
        } else {
            surface.status.stringValue = ""
        }
        surface.status.toolTip = selectionTip
        if surface.status.stringValue != previous { surface.needsLayout = true }
    }

    func reportError(_ error: Error) {
        selectionTip = error.localizedDescription
        updateStatus()
    }

    func actionItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc func newFile() { NSDocumentController.shared.newDocument(nil) }
    @objc func openFile() { NSDocumentController.shared.openDocument(nil) }
    @objc func openLocalLibrary() {
        do {
            NSWorkspace.shared.open(try MindDocument.localLibrary())
        } catch { reportError(error) }
    }
    @objc func saveFile() {
        commitPending()
        guard let model, !renamingFile else { return }
        if model.fileURL == nil { chooseWorkbookDestination(.xmind) }
        else { model.save(nil) }
    }
    @objc func saveAsFile() {
        commitPending()
        if !renamingFile { chooseWorkbookDestination(.xmind) }
    }
    @objc func renameFile() {
        guard let model, !renamingFile, surface.documentNameField.isHidden, window?.attachedSheet == nil else { return }
        commitPending()
        selectionTip = nil
        surface.showDocumentNameField(model.fileURL?.deletingPathExtension().lastPathComponent ?? "")
        updateStatus()
    }

    private func finishFileName(accept: Bool, focusCanvas: Bool = true) {
        let field = surface.documentNameField
        guard !field.isHidden else { return }
        let name = ((field.currentEditor() as? NSTextView)?.string ?? field.stringValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        surface.hideDocumentNameField()
        if focusCanvas { window?.makeFirstResponder(surface.editingSurface) }
        selectionTip = nil
        updateStatus()
        guard accept, !name.isEmpty, let model else {
            if recentAfterNaming != nil { surface.recentSidebar?.showMessage() }
            recentAfterNaming = nil
            return
        }
        let sourceFolder = model.fileURL?.deletingLastPathComponent().standardizedFileURL
        renamingFile = true
        model.renameFile(to: name) { [weak self] error in
            guard let self else { return }
            renamingFile = false
            synchronizeWindowTitleWithDocumentName()
            if let error {
                selectionTip = error.localizedDescription
                if focusCanvas || recentAfterNaming != nil, window?.isKeyWindow == true { surface.showDocumentNameField(name) }
            } else if let url = recentAfterNaming {
                recentAfterNaming = nil
                openRecent(url)
            } else if let sourceFolder, let saved = model.fileURL, saved.deletingLastPathComponent().standardizedFileURL != sourceFolder {
                selectionTip = "原位置无法改名，已将「\(saved.lastPathComponent)」保存到本地导图库。"
            }
            updateStatus()
        }
    }
    @objc func addChild() { insert(sibling: false) }
    @objc func addSibling() { insert(sibling: true) }
    @objc func deleteTopic() { canvasPerformed(.delete) }
    @objc func renameTopic() {
        if surface.isOutlineMode { beginOutlineTitle() }
        else { surface.canvas.beginEditing(selectedID) }
    }
    @objc func foldTopic() { canvasPerformed(.fold) }
    @objc func fit() { surface.canvas.fit(animated: true) }
    @objc func zoomIn() { surface.canvas.zoomBy(1.17, animated: true) }
    @objc func zoomOut() { surface.canvas.zoomBy(1 / 1.17, animated: true) }
    @objc func showRecentDocuments() {
        if surface.recentSidebar == nil { surface.recentSidebar = RecentSidebar() }
        let recent = surface.recentSidebar
        recent?.onOpen = { [weak self] in self?.openRecent($0) }
        recent?.setCurrent(model?.fileURL)
        if !surface.isOutlineMode { finishOutlineTitle(accept: true, focusOutline: false) }
        surface.recentSelected = true
        surface.outlineVisible = true
        surface.toggleOutline.activate(true)
        surface.layoutSubtreeIfNeeded()
    }

    @objc func showOutlineSidebar() {
        cancelRecentNavigation()
        surface.recentSelected = false
        surface.layoutSubtreeIfNeeded()
        window?.makeFirstResponder(surface.editingSurface)
    }

    private func cancelRecentNavigation() {
        openingRecent = nil
        recentAfterNaming = nil
        surface.recentSidebar?.showMessage()
    }

    private func openRecent(_ url: URL) {
        guard let source = model, let window, window.attachedSheet == nil,
              surface.showsRecents, openingRecent == nil else { return }
        let documents = NSDocumentController.shared
        if documents.document(for: url) === source {
            cancelRecentNavigation()
            window.makeFirstResponder(surface.editingSurface)
            return
        }
        if let other = documents.document(for: url)?.windowControllers.first(where: { $0.window?.isVisible == true || $0.window?.isMiniaturized == true }) {
            if other.window?.isMiniaturized == true { other.window?.deminiaturize(nil) }
            other.showWindow(nil)
            RecentDocuments.record(url)
            return
        }
        commitPending()
        guard !renamingFile, pendingAssetImports == 0 else {
            surface.recentSidebar?.showMessage("当前操作完成后，点选导图即可切换。")
            return
        }
        if source.fileURL == nil, source.isDocumentEdited {
            renameFile()
            recentAfterNaming = url
            surface.recentSidebar?.showMessage("先为当前导图命名，回车保存后即会切换。")
            return
        }

        let token = UUID()
        openingRecent = token
        surface.recentSidebar?.showMessage()
        func canContinue() -> Bool {
            guard openingRecent == token else { return false }
            guard self.document as? MindDocument === source, self.window?.isVisible == true else {
                openingRecent = nil
                return false
            }
            return true
        }
        func openTarget(_ saveError: Error?) {
            guard canContinue() else { return }
            if let saveError {
                openingRecent = nil
                surface.recentSidebar?.showMessage("当前导图保存失败。\(saveError.localizedDescription)")
                return
            }
            documents.openDocument(withContentsOf: url, display: false) { [self] result, wasOpen, error in
                let target = result as? MindDocument
                guard canContinue() else {
                    if !wasOpen, let target, target.windowControllers.isEmpty, !target.isDocumentEdited { target.close() }
                    return
                }
                openingRecent = nil
                guard let target, error == nil else {
                    surface.recentSidebar?.showMessage("无法打开导图。\(error?.localizedDescription ?? "")")
                    return
                }
                if let other = target.windowControllers.first {
                    other.showWindow(nil)
                    return
                }
                // An edit may have started while the file was being saved or read.
                guard !source.hasUnautosavedChanges, !hasPendingManualEdit, pendingAssetImports == 0 else {
                    if !wasOpen { target.close() }
                    surface.recentSidebar?.showMessage("当前导图有新的编辑，完成后再点选文件即可。")
                    return
                }
                let recent = surface.recentSidebar
                let outlineMode = surface.isOutlineMode
                surface.recentSidebar = nil
                source.removeWindowController(self)
                self.window = nil
                let next = target.attachEditor(reusing: window)
                next.surface.isOutlineMode = outlineMode
                next.surface.recentSidebar = recent
                next.showRecentDocuments()
                window.makeFirstResponder(next.surface.editingSurface)
                if source.windowControllers.isEmpty { source.close() }
            }
        }
        if source.fileURL != nil, source.hasUnautosavedChanges {
            source.autosave(withImplicitCancellability: false) { error in
                RunLoop.main.perform { openTarget(error) }
            }
        } else { openTarget(nil) }
    }

    @objc func toggleOutline() {
        surface.outlineVisible.toggle()
        if !surface.outlineVisible {
            cancelRecentNavigation()
            window?.makeFirstResponder(surface.editingSurface)
        }
        surface.toggleOutline.activate(surface.outlineVisible)
        surface.layoutSubtreeIfNeeded()
    }
    @objc func toggleOutlineView() {
        commitPending()
        surface.canvas.endLinking()
        surface.canvas.clearImageSelection()
        layoutPicker.performClose(nil)
        surface.isOutlineMode.toggle()
        if surface.isOutlineMode { surface.canvas.selectedAnnotation = nil }
        surface.layoutSubtreeIfNeeded()
        surface.outline.reloadData()
        refreshOutline()
        window?.makeFirstResponder(surface.editingSurface)
        if !surface.isOutlineMode { surface.canvas.reveal(selectedID) }
        updateStatus()
    }
    @objc func toggleNightMode() {
        let night = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
        UserDefaults.standard.set(night, forKey: MozhiApp.nightModePreference)
        NSApp.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
    }
    @objc func findTopic() {
        if surface.showsRecents { surface.recentSidebar?.focusSearch(); return }
        if !surface.isOutlineMode && !surface.outlineVisible { toggleOutline() }
        window?.makeFirstResponder(surface.search)
        surface.search.selectText(nil)
    }
    @objc private func openLink(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { canvasOpenLink(id) }
    }

    func canvasOpenLink(_ topicID: String) {
        guard let model, let topic = model.workbook.topic(topicID, in: sheetIndex) else { return }
        if topic.attachmentPath != nil { canvasOpenAttachment(topicID); return }
        guard TopicLink.canOpen(topic.link) else { return }
        if topic.link.hasPrefix("xmind:#") {
            let id = String(topic.link.dropFirst(7))
            let index = model.workbook.path(to: id, in: sheetIndex) != nil ? sheetIndex :
                model.workbook.sheets.indices.first { model.workbook.path(to: id, in: $0) != nil }
            if let index {
                switchSheet(to: model.workbook.sheets[index].id)
                selectFromOutline(id)
            } else { selectionTip = "链接的主题已不存在"; updateStatus() }
        } else if let url = URL(string: topic.link) {
            if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
                selectionTip = "找不到链接的文件或文件夹"; updateStatus()
            } else if !openExternalURL(url) { selectionTip = "无法打开此链接"; updateStatus() }
        }
    }

    @objc private func openAttachment(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { canvasOpenAttachment(id) }
    }

    func canvasOpenAttachment(_ id: String) {
        guard let model, let path = model.workbook.topic(id, in: sheetIndex)?.attachmentPath else { return }
        do {
            let file = try model.materializeAttachment(at: path)
            if !NSWorkspace.shared.open(file) {
                selectionTip = "找不到能打开此附件的应用"
                updateStatus()
            }
        } catch { reportError(error) }
    }

    @objc private func exportAttachment(_ sender: NSMenuItem) {
        guard let model, let id = sender.representedObject as? String,
              let path = model.workbook.topic(id, in: sheetIndex)?.attachmentPath else { return }
        saveExport(name: URL(fileURLWithPath: path).lastPathComponent, type: nil) {
            try model.assetData(at: path)
        }
    }

    @objc private func removeTopicImage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        removeImage(from: id)
    }

    private func removeImage(from id: String) {
        let index = sheetIndex
        model?.change("移除图片") { workbook in
            guard workbook.topic(id, in: index)?.imagePath != nil else { return false }
            workbook.edit(id, in: index) { $0["image"] = nil }
            return true
        }
    }

    @objc func addDetached() { createDetached(at: nil) }

    @objc private func addDetachedFromMenu(_ sender: NSMenuItem) {
        createDetached(at: (sender.representedObject as? NSValue)?.pointValue)
    }

    private func createDetached(at position: CGPoint?) {
        surface.canvas.endLinking()
        commitPending()
        guard let model else { return }
        let index = sheetIndex
        let root = model.workbook.sheets[index].root
        var topic = newTopic(nextTitle("自由主题", among: root.children("detached")))
        if let position {
            topic["position"] = ["x": Double(position.x - 48), "y": Double(position.y - 19)]
        }
        model.change("添加自由主题") { workbook in
            workbook.edit(root.id, in: index) { $0.setChildren(root.children("detached") + [topic], group: "detached") }
            seedSelection(topic.id)
            return true
        }
        surface.canvas.reveal(topic.id)
    }

    @objc func startRelationship() {
        commitPending()
        if surface.isOutlineMode { toggleOutlineView() }
        selectionTip = nil
        if surface.canvas.isLinking {
            surface.canvas.endLinking()
        } else if selectedIDs.count == 2, let other = selectedIDs.first(where: { $0 != selectedID }) {
            addRelationship(from: selectedID, to: other)
        } else {
            surface.canvas.selectedAnnotation = nil
            surface.canvas.beginLinking(from: selectedID.isEmpty ? nil : selectedID)
        }
        updateStatus()
    }

    @objc private func renameRelation(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { editRelationshipTitle(id) }
    }

    private func editRelationshipTitle(_ id: String) {
        guard let model, let current = model.workbook.sheets[sheetIndex].relationships.first(where: { $0.id == id }) else { return }
        if surface.isOutlineMode { toggleOutlineView() }
        revealTopicPaths([current["end1Id"] as? String, current["end2Id"] as? String].compactMap { $0 })
        if !surface.canvas.beginEditingRelationship(id) {
            selectionTip = "找不到两端主题，无法定位关联线"
            updateStatus()
        }
    }

    func canvasRenameRelationship(_ id: String, to text: String) {
        let index = sheetIndex
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        model?.change("编辑关联文字", scope: .relationships) { workbook in
            var relations = workbook.sheets[index].relationships
            guard let item = relations.firstIndex(where: { $0.id == id }), relations[item].title != name else { return false }
            relations[item]["title"] = name
            workbook.sheets[index]["relationships"] = relations
            return true
        }
    }

    @objc private func removeRelation(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { deleteRelationship(id) }
    }

    private func deleteRelationship(_ id: String) {
        let index = sheetIndex
        model?.change("删除关联线", scope: .relationships) { workbook in
            let old = workbook.sheets[index].relationships
            let relations = old.filter { $0.id != id }
            guard relations.count != old.count else { return false }
            workbook.sheets[index]["relationships"] = relations.isEmpty ? nil : relations
            return true
        }
    }

    @objc func addSheet() {
        guard let model else { return }
        commitPending()
        let names = Set(model.workbook.sheets.map(\.title))
        var next = model.workbook.sheets.count + 1
        while names.contains("画布 \(next)") { next += 1 }
        let sheet = newSheet("画布 \(next)")
        model.change("新增画布") { workbook in workbook.sheets.append(sheet); return true }
        switchSheet(to: sheet.id)
    }

    @objc func renameSheet() { renameSheetWithID(sheetID) }
    @objc func deleteSheet() { deleteSheetWithID(sheetID) }

    @objc private func renameTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { renameSheetWithID(id) }
    }

    @objc private func renameTabFromButton(_ sender: NSButton) {
        guard let sheets = model?.workbook.sheets, sheets.indices.contains(sender.tag) else { return }
        renameSheetWithID(sheets[sender.tag].id)
    }

    @objc private func deleteTab(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { deleteSheetWithID(id) }
    }

    private func renameSheetWithID(_ id: String) {
        commitPending()
        guard let sheets = model?.workbook.sheets, let index = sheets.firstIndex(where: { $0.id == id }) else { return }
        tabDraftID = id
        surface.showTabNameField(at: index, name: sheets[index].title)
        updateStatus()
    }

    private func finishTabName(accept: Bool, restoreFocus: Bool = true) {
        guard let id = tabDraftID else { return }
        tabDraftID = nil
        let field = surface.tabNameField
        let text = field.currentEditor()?.string ?? field.stringValue
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        surface.hideTabNameField()
        if restoreFocus { window?.makeFirstResponder(surface.editingSurface) }
        updateStatus()
        guard accept, !name.isEmpty else { return }
        model?.change("重命名画布") { workbook in
            guard let index = workbook.sheets.firstIndex(where: { $0.id == id }),
                  name != workbook.sheets[index].title else { return false }
            workbook.sheets[index]["title"] = name
            return true
        }
    }

    private func deleteSheetWithID(_ id: String) {
        guard let model, model.workbook.sheets.count > 1 else { NSSound.beep(); return }
        commitPending()
        model.change("删除画布") { workbook in
            guard let index = workbook.sheets.firstIndex(where: { $0.id == id }) else { return false }
            workbook.sheets.remove(at: index)
            if sheetID == id { sheetID = workbook.sheets[min(index, workbook.sheets.count - 1)].id; seedSelection("") }
            return true
        }
    }

    @objc private func changeSheetFromButton(_ sender: NSButton) {
        guard let sheets = model?.workbook.sheets, sheets.indices.contains(sender.tag) else { return }
        switchSheet(to: sheets[sender.tag].id)
    }

    @objc private func chooseLayout() {
        if layoutPicker.isShown { layoutPicker.performClose(nil); return }
        guard let root = model?.workbook.sheets[sheetIndex].root else { return }
        let choices = LayoutPickerView(selected: root.mapLayout, target: self, action: #selector(changeLayout(_:)))
        let controller = NSViewController()
        controller.view = choices
        layoutPicker.contentViewController = controller
        layoutPicker.contentSize = choices.frame.size
        layoutPicker.behavior = .transient
        layoutPicker.show(relativeTo: surface.layoutChoice.bounds, of: surface.layoutChoice, preferredEdge: .maxY)
    }

    @objc private func changeLayout(_ sender: LayoutChoiceButton) {
        layoutPicker.performClose(nil)
        guard let model else { return }
        let raw = sender.mapLayout.rawValue
        let index = sheetIndex
        let root = model.workbook.sheets[index].root
        guard MapLayout(xmindStructure: root["structureClass"] as? String) != sender.mapLayout else { return }
        commitPending()
        model.change("更改导图布局") { workbook in
            workbook.edit(root.id, in: index) { $0["structureClass"] = raw }
            return true
        }
        surface.canvas.fit(animated: true)
    }

    @objc private func showShareMenu() {
        shareMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: surface.share.bounds.maxY + 3), in: surface.share)
    }

    func shareMenu() -> NSMenu {
        let menu = NSMenu(title: "保存与导出")
        menu.addItem(actionItem("保存", #selector(saveFile), key: "s"))
        menu.addItem(.separator())
        menu.addItem(actionItem("所有画布 · XMind (.xmind)…", #selector(exportXMind)))
        menu.addItem(actionItem("当前画布 · PNG…", #selector(exportPNG)))
        menu.addItem(actionItem("当前画布 · PDF…", #selector(exportPDF)))
        menu.addItem(actionItem("所有画布 · Markdown (.md)…", #selector(exportMarkdown)))
        return menu
    }

    @objc func exportPNG() { exportCanvas("png", type: .png) }
    @objc func exportPDF() { exportCanvas("pdf", type: .pdf) }
    @objc func exportXMind() {
        commitPending()
        guard let model else { return }
        let name = model.fileURL?.deletingPathExtension().lastPathComponent ?? model.displayName ?? "未命名"
        chooseExportDestination(name: name + " 副本.xmind", type: UTType(importedAs: MindDocument.xmindType)) { [weak self] url in
            model.exportCopy(to: url) { [weak self] error in
                if let error { self?.reportError(error) }
            }
        }
    }
    @objc func exportMarkdown() {
        commitPending()
        if !renamingFile { chooseWorkbookDestination(.markdown) }
    }

    private func chooseWorkbookDestination(_ format: WorkbookFormat) {
        guard let model, let window, window.attachedSheet == nil else { return }
        let name = model.fileURL?.deletingPathExtension().lastPathComponent ?? model.displayName ?? "未命名"
        let dialog = WorkbookSavePanel(stem: name, directory: model.fileURL?.deletingLastPathComponent(), format: format)
        dialog.panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = dialog.panel.url else { return }
            model.saveWorkbook(to: url, format: dialog.format) { error in
                if let error { self?.reportError(error) }
            }
        }
    }

    private func exportCanvas(_ format: String, type: UTType) {
        commitPending()
        guard let model else { return }
        let title = model.workbook.sheets[sheetIndex].title
        let name = (title.isEmpty ? model.displayName : title) + "." + format
        saveExport(name: name, type: type) { [weak self] in
            guard let self else { throw MapFileError.invalidWorkbook }
            return try self.surface.canvas.export(format)
        }
    }

    private func saveExport(name: String, type: UTType?, data: @escaping () throws -> Data) {
        chooseExportDestination(name: name, type: type) { [weak self] url in
            do { try data().write(to: url, options: .atomic) }
            catch { self?.reportError(error) }
        }
    }

    private func chooseExportDestination(name: String, type: UTType?, export: @escaping (URL) -> Void) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "／")
        if let type { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            export(url)
        }
    }

}
