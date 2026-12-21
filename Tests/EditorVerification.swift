import AppKit
import PDFKit

enum EditorVerification {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let type = "org.xmind.openformat.xmind"

    static var folder: URL? {
        guard let option = CommandLine.arguments.firstIndex(of: "--verify"),
              CommandLine.arguments.indices.contains(option + 1) else { return nil }
        return URL(fileURLWithPath: CommandLine.arguments[option + 1], isDirectory: true)
    }

    static func run(at folder: URL) {
        do {
            if CommandLine.arguments.contains("--windows-roundtrip") {
                try verifyWindowsRoundTrip(at: folder)
                print("PASS: macOS read Windows recovery files and edited rich text, boundaries, curves and pictures")
                exit(EXIT_SUCCESS)
            }
            if CommandLine.arguments.contains("--markdown-export") {
                try verifyMarkdownExport(at: folder)
                print("PASS: Native Save As, Markdown export, workbook structure and document identity")
                exit(EXIT_SUCCESS)
            }
            if CommandLine.arguments.contains("--topic-inserts") {
                try verifyTopicInserts(at: folder)
                print("PASS: Rich notes, labels, and links in the native editor")
                exit(EXIT_SUCCESS)
            }
            if CommandLine.arguments.contains("--recent-files") {
                try verifyRecentFiles(at: folder)
                try verifyRecentSidebar(at: folder)
                print("PASS: Single-window recent sidebar, draft naming, switching and persistence")
                print("PASS: Native open, save as, rename, moved bookmarks and recovery of older local files")
                exit(EXIT_SUCCESS)
            }
            if CommandLine.arguments.contains("--live-titles") {
                let document = MindDocument()
                document.useExample()
                document.makeWindowControllers()
                guard let editor = document.windowControllers.first as? EditorController, let window = editor.window else {
                    throw Failure("Could not open the title editing fixture")
                }
                editor.surface.layoutSubtreeIfNeeded()
                try verifySingleLineComposition(editor, topicID: document.workbook.sheets[0].root.id, in: window)
                try verifyLiveTopicSizing(editor, document: document, in: window)
                print("PASS: On-screen IME composition, wrapping, and complete topic titles")
                exit(EXIT_SUCCESS)
            }
            if CommandLine.arguments.contains("--boundary-spacing") {
                try verifyBoundarySpacing(at: folder)
                try verifyTimeline(at: folder)
                print("PASS: Boundary spacing and timeline layouts")
                fflush(stdout)
                exit(EXIT_SUCCESS)
            }
            if CommandLine.arguments.contains("--mcp-only") {
                try verifyMCPTransaction()
                print("PASS: Native preview and draft input preservation")
                fflush(stdout)
                exit(EXIT_SUCCESS)
            }
            try verifyMarkdownExport(at: folder)
            try verifyTopicInserts(at: folder)
            try verifyContainers(at: folder)
            try verifyTimeline(at: folder)
            try verifyBoundarySpacing(at: folder)
            try verifyRecentFiles(at: folder)
            try verifyRecentSidebar(at: folder)
            try verifySheetTabs(at: folder)
            try verifyInlineFileNaming()
            try verifyRootFolding(at: folder)
            try verifyMagneticDrops(at: folder)
            try verifyInsertedAssets(at: folder)
            try verifyMCPTransaction()
            try verifyEditor(at: folder)
            print("PASS: AI clipboard contents and feedback, toolbar, native MCP, and editor regressions")
            fflush(stdout)
            exit(EXIT_SUCCESS)
        } catch {
            fputs("Verification failed: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private static func verifyMarkdownExport(at folder: URL) throws {
        let files = FileManager.default
        let source = folder.appendingPathComponent("markdown-outline.xmind")
        let original = try Data(contentsOf: source)
        let expected = try Data(contentsOf: folder.appendingPathComponent("markdown-expected.md"))
        let doc = try MindDocument(contentsOf: source, ofType: type)
        let editor = doc.attachEditor()
        guard let window = editor.window else { throw Failure("Missing export window") }
        defer { window.orderOut(nil); doc.close() }
        window.orderBack(nil)
        func waitFor(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(6)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.04)) }
            return condition()
        }
        func savePanel() throws -> (NSSavePanel, NSPopUpButton) {
            guard waitFor({ window.attachedSheet is NSSavePanel }), let panel = window.attachedSheet as? NSSavePanel,
                  let row = panel.accessoryView as? NSStackView,
                  let picker = row.arrangedSubviews.compactMap({ $0 as? NSPopUpButton }).first else {
                throw Failure("Missing workbook format chooser")
            }
            return (panel, picker)
        }
        let stem = "导出-" + UUID().uuidString + ".v2"
        let target = folder.appendingPathComponent(stem + ".md")
        defer { try? files.removeItem(at: target) }
        editor.saveAsFile()
        let (panel, picker) = try savePanel()
        try expect(picker.titleOfSelectedItem == WorkbookFormat.xmind.title, "Save As defaults to XMind")
        panel.nameFieldStringValue = stem + ".xmind"
        picker.selectItem(withTitle: WorkbookFormat.markdown.title)
        try expect(picker.sendAction(picker.action, to: picker.target) && panel.nameFieldStringValue == stem + ".md" &&
                   panel.allowedContentTypes.first?.preferredFilenameExtension == "md", "Changing format replaces only the suffix")
        panel.cancel(nil)
        try expect(waitFor({ window.attachedSheet == nil }) && !files.fileExists(atPath: target.path), "Cancel leaves no file")
        var failure: Error?
        doc.saveWorkbook(to: target, format: .markdown) { failure = $0 }
        if let failure { throw failure }
        let result = try Data(contentsOf: target)
        try expect(result == expected && doc.fileURL == source, "All sheets, nested topics, notes, links and labels match the Markdown fixture")
        editor.exportMarkdown()
        let (sharePanel, sharePicker) = try savePanel()
        try expect(sharePicker.titleOfSelectedItem == WorkbookFormat.markdown.title, "The direct export opens with Markdown selected")
        sharePanel.cancel(nil)
        try expect(waitFor({ window.attachedSheet == nil }), "Cancel dismisses the picker")

        var refused = false
        doc.saveWorkbook(to: source, format: .markdown) { refused = $0 != nil }
        let unchanged = try Data(contentsOf: source)
        try expect(refused && unchanged == original, "A Markdown export cannot replace the source XMind file")
        let draft = MindDocument()
        draft.change("输入") { book in book.sheets = [newSheet("新画布", root: newTopic("尚未保存的主题"))]; return true }
        draft.saveWorkbook(to: target, format: .markdown) { failure = $0 }
        if let failure { throw failure }
        let draftText = try String(contentsOf: target, encoding: .utf8)
        try expect(draft.fileURL == nil && draft.isDocumentEdited && draftText.contains("尚未保存的主题"), "Export includes edits and keeps a draft unsaved")
        draft.close()
        for kind in ["modern", "legacy"] {
            let original = try MindDocument(contentsOf: folder.appendingPathComponent(kind + "-original.xmind"), ofType: type)
            original.saveWorkbook(to: folder.appendingPathComponent(kind + ".md"), format: .markdown) { failure = $0 }
            original.close()
            if let failure { throw failure }
        }
    }

    private static func expectRootAtActualSize(_ editor: EditorController) throws {
        let canvas = editor.surface.canvas
        guard let scene = canvas.scene, let root = scene.byID[scene.rootID] else {
            throw Failure("Missing root in the opened sheet")
        }
        let frame = canvas.viewport(root.rect)
        try expect(canvas.zoom == 1 && editor.surface.zoomLabel.stringValue == "100%" &&
                   editor.activeTopicIDs == [root.id] && abs(frame.midX - canvas.bounds.midX) < 0.5 &&
                   abs(frame.midY - canvas.bounds.midY) < 0.5,
                   "The selected root opens at actual size in the center of the visible canvas")
    }

    private static func verifyTopicInserts(at folder: URL) throws {
        let doc = MindDocument()
        let file = folder.appendingPathComponent("项目资料 复盘.txt")
        try Data("资料".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var root = newTopic("新品评审"), review = newTopic("评审要点"), deliver = newTopic("交付资料")
        let target = newTopic("复盘清单")
        deliver["labels"] = ["待确认", "运营"]
        root.setChildren([review, deliver, newTopic("发布排期")])
        root["structureClass"] = MapLayout.right.rawValue
        doc.change("示例") { book in
            book.sheets = [newSheet("项目计划", root: root), newSheet("行动记录", root: target)]
            return true
        }
        var openedURLs: [URL] = []
        let editor = EditorController(model: doc, openExternalURL: { openedURLs.append($0); return true })
        doc.addWindowController(editor)
        guard let window = editor.window else { throw Failure("Missing editor") }
        defer { window.orderOut(nil); doc.close() }
        window.makeKeyAndOrderFront(nil)
        editor.surface.layoutSubtreeIfNeeded()
        let canvas = editor.surface.canvas
        let firstSheet = doc.workbook.sheets[0].id

        func open(_ kind: TopicInsert, _ id: String) throws -> TopicInspector {
            let menu = editor.canvasMenu(for: id)
            let items = kind == .note || kind == .labels ? menu : menu.item(withTitle: "链接")?.submenu
            guard let item = items?.item(withTitle: kind.title), let action = item.action,
                  NSApp.sendAction(action, to: item.target, from: item),
                  let panel = editor.surface.topicInspector, panel.kind == kind, panel.window === window,
                  window.attachedSheet == nil else { throw Failure("Missing inline editor for " + kind.title) }
            return panel
        }
        let panel = try open(.note, review.id)
        let note = panel.note
        note.insertText("发布前确认\n商品素材\n交付链接", replacementRange: NSRange(location: 0, length: 0))
        note.setSelectedRange(NSRange(location: 0, length: 5))
        for style in ["bold", "italic", "underline"] { note.toggle(style) }
        let listText = (note.string as NSString).range(of: "商品素材")
        note.setSelectedRange(NSRange(location: NSMaxRange(listText), length: 0))
        note.toggleList("bullet")
        try expect(note.string.contains("• 商品素材") && note.selectedRange().length == 0, "List formatting preserves the insertion caret")
        let linkRange = (note.string as NSString).range(of: "交付链接")
        note.applyLink(URL(string: "https://example.org/review")!, range: linkRange)
        note.setSelectedRange(NSRange(location: 0, length: 0))
        panel.apply.performClick(nil)
        review = doc.workbook.topic(review.id, in: 0)!
        let rich = TopicNotes.text(in: review)
        let attrs = TopicNotes.styles(rich.attributes(at: 0, effectiveRange: nil))
        try expect(attrs["bold"] as? Bool == true && attrs["italic"] as? Bool == true && attrs["underline"] as? Bool == true &&
                   rich.attribute(.link, at: rich.length - 1, effectiveRange: nil) != nil && rich.string.contains("• 商品素材"),
                   "Rich format, hyperlinks, and list structure survive committing the editor")
        let literal = NSAttributedString(string: "2026. 计划\n\n", attributes: TopicNotes.base)
        let literalRecord = TopicNotes.record(literal, previous: nil) ?? [:]
        try expect(TopicNotes.text(in: ["notes": literalRecord]).string == literal.string,
                   "Plain numbered text and trailing blank lines round-trip without becoming a list")
        let revision = doc.mcpRevision
        let repeatNote = try open(.note, review.id)
        repeatNote.apply.performClick(nil)
        try expect(doc.mcpRevision == revision, "Viewing a rich note preserves all source data without an undo entry")

        let tags = try open(.labels, review.id)
        tags.input.currentEditor()?.string = "运营，待确认、运营"
        tags.apply.performClick(nil)
        guard let node = canvas.scene?.byID[review.id], let chip = node.labelLayout.chips.first else { throw Failure("Missing label chips") }
        try expect(node.labelLayout.chips.count == 2 && node.chipFrame(chip.frame).minY > node.rect.maxY,
                   "Distinct tags occupy separate badges beneath the topic")
        RunLoop.main.run(until: Date().addingTimeInterval(0.22))
        func click(_ point: CGPoint) {
            let p = canvas.viewport(CGRect(origin: point, size: .zero)).origin
            canvas.mouseDown(with: mouse(.leftMouseDown, at: p, in: canvas))
            canvas.mouseUp(with: mouse(.leftMouseUp, at: p, in: canvas))
        }
        let chipRect = node.chipFrame(chip.frame)
        click(CGPoint(x: chipRect.midX, y: chipRect.midY))
        try expect(editor.surface.topicInspector?.kind == .labels, "Clicking a visible chip reopens its labels")
        editor.surface.topicInspector?.cancel.performClick(nil)
        guard let noteIcon = canvas.indicatorFrame("note.text", for: review.id) else { throw Failure("Missing note icon") }
        click(CGPoint(x: noteIcon.midX, y: noteIcon.midY))
        guard let reopenedText = editor.surface.topicInspector?.note, let layout = reopenedText.layoutManager,
              let textContainer = reopenedText.textContainer else { throw Failure("The note icon did not reopen its text") }
        editor.surface.layoutSubtreeIfNeeded()
        layout.ensureLayout(for: textContainer)
        let glyph = layout.glyphIndexForCharacter(at: reopenedText.string.utf16.count - 1)
        let bounds = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        let anchor = CGPoint(x: bounds.midX + reopenedText.textContainerOrigin.x, y: bounds.midY + reopenedText.textContainerOrigin.y)
        reopenedText.mouseDown(with: mouse(.leftMouseDown, at: anchor, in: reopenedText))
        reopenedText.mouseUp(with: mouse(.leftMouseUp, at: anchor, in: reopenedText))
        try expect(openedURLs.last?.absoluteString == "https://example.org/review", "A single click on a note hyperlink follows the URL")
        editor.surface.topicInspector?.apply.performClick(nil)
        let web = try open(.web, review.id)
        web.input.currentEditor()?.string = "invalid input"
        web.apply.performClick(nil)
        try expect(editor.surface.topicInspector === web && doc.workbook.topic(review.id, in: 0)?.link == "",
                   "An invalid URL leaves the edit open without writing the file")
        web.input.currentEditor()?.string = "example.org/review"
        web.apply.performClick(nil)
        try expect(doc.workbook.topic(review.id, in: 0)?.link == "https://example.org/review", "Web links normalize a pasted hostname")
        guard let webIcon = canvas.indicatorFrame("link", for: review.id) else { throw Failure("Missing website link icon") }
        openedURLs.removeAll()
        click(CGPoint(x: webIcon.midX, y: webIcon.midY))
        try expect(openedURLs.first?.absoluteString == "https://example.org/review", "Clicking a topic web icon follows the saved URL")
        let inside = try open(.topic, review.id)
        inside.input.currentEditor()?.string = target.title
        inside.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: inside.input))
        inside.apply.performClick(nil)
        try expect(doc.workbook.topic(review.id, in: 0)?.link == "xmind:#" + target.id, "A second sheet is searchable by topic title")
        guard let topicIcon = canvas.indicatorFrame("arrow.turn.down.right", for: review.id) else { throw Failure("Missing topic link icon") }
        click(CGPoint(x: topicIcon.midX, y: topicIcon.midY))
        try expect(editor.sheetIndex == 1 && editor.activeTopicID == target.id, "Opening an internal link focuses the destination sheet and topic")
        editor.focusMCPTopic(review.id, sheetID: firstSheet)

        for kind in [TopicInsert.file, .folder] {
            let url = kind == .file ? file : folder
            editor.showTopicInspector(kind, id: deliver.id)
            guard let chooser = window.attachedSheet as? NSOpenPanel else { throw Failure("Missing native URL chooser") }
            try expect(chooser.canChooseDirectories == (kind == .folder) && chooser.canChooseFiles == (kind == .file),
                       "Native chooser accepts the requested target type")
            chooser.cancel(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.16))
            editor.setTopicLink(URL(fileURLWithPath: url.path, isDirectory: kind == .folder).absoluteString, topic: deliver.id, sheet: firstSheet)
            guard let stored = doc.workbook.topic(deliver.id, in: 0), let reopened = URL(string: stored.link) else { throw Failure("Missing file link") }
            try expect(reopened.path == url.path && reopened.hasDirectoryPath == (kind == .folder) && stored.attachmentPath == nil,
                       "Local file and directory links preserve the original target")
            guard let icon = canvas.indicatorFrame(kind == .folder ? "folder" : "doc", for: deliver.id) else { throw Failure("Missing local link icon") }
            click(CGPoint(x: icon.midX, y: icon.midY))
            try expect(openedURLs.last?.path == url.path, "Clicking the local link sends the original file or directory to macOS")
        }
        let reopenedNote = try open(.note, review.id)
        let before = doc.mcpRevision
        reopenedNote.note.insertText("取消", replacementRange: NSRange(location: 0, length: 0))
        reopenedNote.cancel.performClick(nil)
        try expect(doc.mcpRevision == before && !doc.workbook.topic(review.id, in: 0)!.noteText.contains("取消"), "Escape/cancel discards a draft")

        let sample = try open(.note, review.id)
        sample.note.setSelectedRange(NSRange(location: 0, length: 0))
        window.displayIfNeeded()
        try capture(editor.surface, at: folder.appendingPathComponent("topic-inserts.png"))
        sample.apply.performClick(nil)

        for legacy in [false, true] {
            var book = Workbook()
            let container = legacy ? try XMindFile(data: Data(contentsOf: folder.appendingPathComponent("legacy-original.xmind")), workbook: &book) : XMindFile()
            let id = book.sheets[0].root.id
            book.edit(id, in: 0) {
                $0["notes"] = review["notes"]
                $0["labels"] = ["交付", "运营"]
                $0["href"] = file.absoluteString
            }
            var saved = Workbook()
            _ = try XMindFile(data: container.encode(book), workbook: &saved)
            let restored = saved.sheets[0].root
            let value = TopicNotes.text(in: restored)
            try expect(value.string == rich.string && TopicNotes.styles(value.attributes(at: 0, effectiveRange: nil))["bold"] as? Bool == true &&
                       value.attribute(.link, at: value.length - 1, effectiveRange: nil) != nil && restored.labels == ["交付", "运营"] &&
                       restored.link == file.absoluteString, "Native and legacy XMind packages preserve rich notes, links and labels")
        }
    }

    private static func verifyWindowsRoundTrip(at folder: URL) throws {
        for format in ["modern", "legacy"] {
            let recovered = folder.appendingPathComponent("\(format)-recovery/框架思维导图-222.xmind")
            var recoveredBook = Workbook()
            let saved = try XMindFile(data: Data(contentsOf: recovered), workbook: &recoveredBook)
            let savedRoot = recoveredBook.sheets[0].root
            guard savedRoot.title == "保留本地修改",
                  savedRoot.children().contains(where: { $0.title == "删除后新增" }),
                  let savedImage = savedRoot.imagePath, let imageData = saved.imageData(at: savedImage), NSImage(data: imageData) != nil,
                  let attachment = savedRoot.children().compactMap({ $0.attachmentPath }).first,
                  let data = try saved.attachmentData(at: attachment), !data.isEmpty else {
                throw Failure("Missing edits or resources in recovered Windows \(format) file")
            }
            let source = folder.appendingPathComponent("parity-\(format).xmind")
            var book = Workbook()
            let container = try XMindFile(data: Data(contentsOf: source), workbook: &book)
            let root = book.sheets[0].root
            guard let free = root.children("detached").first(where: { $0.title == "跨端自由主题" }),
                  let position = free["position"] as? [String: Double],
                  position == ["x": -109.25, "y": 89.5], free.children().first?.title == "随主题拖动",
                  book.moveToCanvas(free.id, x: -101.25, y: 96.5, in: 0) else {
                throw Failure("Windows floating topic did not round-trip in the native editor")
            }
            guard let topic = root.children().first(where: { $0.title == "双端笔记" }),
                  let imgPath = topic.imagePath, let bytes = container.imageData(at: imgPath),
                  let decoded = NSImage(data: bytes), decoded.size.width > 0,
                  var image = topic["image"] as? MapObject, image["width"] as? Double == 160,
                  var boundaries = root["boundaries"] as? [MapObject],
                  let frame = boundaries.firstIndex(where: { $0.title == "跨端外框" }) else {
                throw Failure("Windows \(format) image or boundary is missing in the native editor")
            }
            var relations = book.sheets[0].relationships
            guard let arc = relations.firstIndex(where: { $0.title == "跨端关联" }),
                  RelationshipControls.point(in: relations[arc], at: 0) == CGPoint(x: 87, y: -42),
                  RelationshipControls.point(in: relations[arc], at: 1) == CGPoint(x: -60, y: 31) else {
                throw Failure("Windows \(format) relationship is missing its editable control points")
            }
            let note = NSMutableAttributedString(attributedString: TopicNotes.text(in: topic))
            let styled = TopicNotes.styles(note.attributes(at: 2, effectiveRange: nil))
            try expect(note.string == "编辑参考\n• 要点\n1. 执行" &&
                       TopicNotes.styles(note.attributes(at: 0, effectiveRange: nil))["bold"] as? Bool == true &&
                       styled["link"] as? String == "https://example.org/notes" && styled["italic"] as? Bool == true &&
                       styled["underline"] as? Bool == true, "Editable Windows note, \(format)")
            note.insert(NSAttributedString(string: "已复核", attributes: TopicNotes.textStyle(["underline": true])), at: 4)
            image["width"] = 212.0; image["height"] = 212.0
            book.edit(topic.id, in: 0) { item in
                item["image"] = image
                item["notes"] = TopicNotes.record(note, previous: item["notes"] as? MapObject)
            }
            boundaries[frame]["title"] = "Mac 外框"
            book.edit(root.id, in: 0) { $0["boundaries"] = boundaries }
            relations[arc]["title"] = "Mac 关联"
            relations[arc]["controlPoints"] = RelationshipControls(first: CGPoint(x: 99, y: -42), second: CGPoint(x: -60, y: 31)).data
            book.sheets[0]["relationships"] = relations
            try container.encode(book).write(to: folder.appendingPathComponent("mac-return-\(format).xmind"), options: .atomic)
        }
    }

    private static func verifyRecentFiles(at folder: URL) throws {
        let manager = FileManager.default
        let fixtureID = mapID()
        let external = folder.standardizedFileURL.appendingPathComponent("项目资料-" + fixtureID, isDirectory: true)
        let archive = external.appendingPathComponent("归档", isDirectory: true)
        try manager.createDirectory(at: archive, withIntermediateDirectories: true)
        let library = try MindDocument.localLibrary().standardizedFileURL
        let legacy = library.appendingPathComponent("课程备课-" + fixtureID + ".xmind")
        defer {
            try? manager.removeItem(at: legacy)
            try? manager.removeItem(at: external)
        }
        var course = newTopic("课程备课")
        course["structureClass"] = MapLayout.right.rawValue
        course.setChildren(["学员提问", "案例讨论", "练习与复盘"].map(newTopic))
        let syllabus = Workbook(sheets: [newSheet("课程大纲", root: course)])
        try XMindFile().encode(syllabus).write(to: legacy, options: .withoutOverwriting)
        let controller = NSDocumentController.shared
        guard controller is RecentDocumentController,
              let doc = try controller.openUntitledDocumentAndDisplay(false) as? MindDocument else {
            throw Failure("The shared document controller handles the native open paths")
        }
        doc.useExample()
        let first = external.appendingPathComponent("新品上市计划.xmind")
        let savedAs = external.appendingPathComponent("时间轴初稿.xmind")
        let renamed = external.appendingPathComponent("上新排期.xmind")
        let moved = archive.appendingPathComponent("上新排期.xmind")
        let copy = external.appendingPathComponent("导出副本.xmind")
        try doc.writeNewFile(at: first)
        doc.change("整理上新排期") { workbook in
            var timeline = newTopic("上新排期")
            timeline["structureClass"] = MapLayout.timeline.rawValue
            timeline.setChildren(["选品", "预热", "上新", "复盘"].map(newTopic))
            workbook = Workbook(sheets: [newSheet("里程碑", root: timeline)])
            return true
        }
        func wait(_ perform: (@escaping (Error?) -> Void) -> Void) throws {
            var finished = false, failure: Error?
            perform { failure = $0; finished = true }
            let deadline = Date().addingTimeInterval(6)
            while !finished && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.025)) }
            if let failure { throw failure }
            try expect(finished, "Native document operation completed")
        }
        try wait { doc.saveWorkbook(to: savedAs, format: .xmind, completion: $0) }
        try wait { doc.renameFile(to: "上新排期", completion: $0) }
        try wait { doc.exportCopy(to: copy, completion: $0) }
        doc.close()
        func files() -> [RecentFile] {
            RecentDocuments.files(systemRecent: [first, legacy, savedAs], library: library)
        }
        let before = files().map(\.url)
        try expect(before.first == renamed && before.contains(first) && !before.contains(savedAs) && !before.contains(copy),
                   "Save As keeps the original, renaming replaces the old path, and exports do not displace recents")
        try manager.moveItem(at: renamed, to: moved)
        try wait { complete in
            controller.openDocument(withContentsOf: first, display: false) { document, _, error in
                document?.close()
                complete(error)
            }
        }
        let recent = files()
        try expect(recent.first?.url == first && recent.filter { $0.url == first }.count == 1 &&
                   recent.filter { $0.url == legacy }.count == 1, "Recent opens sort first and legacy library entries are deduplicated")
        try expect(recent.contains { $0.url == moved && $0.matches("归档") && $0.matches("排期") } &&
                   !recent.contains { $0.url == renamed }, "A moved map can be found by its new location or name")

        let inbox = external.appendingPathComponent("只读附件", isDirectory: true)
        try manager.createDirectory(at: inbox, withIntermediateDirectories: false)
        let attachment = inbox.appendingPathComponent("项目：上线计划（草稿）.xmind")
        let original = try Data(contentsOf: legacy)
        try original.write(to: attachment)
        let newTitle = "上线计划-" + fixtureID
        let localCopy = library.appendingPathComponent(newTitle + ".xmind")
        defer {
            try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inbox.path)
            try? manager.removeItem(at: localCopy)
        }
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: inbox.path)
        let locked = try MindDocument(contentsOf: attachment, ofType: type)
        controller.addDocument(locked)
        defer { locked.close() }
        locked.change("编辑附件") { workbook in
            var edited = workbook.sheets[0].root
            edited["title"] = "改名前的最新内容"
            workbook.sheets[0]["rootTopic"] = edited
            return true
        }
        let editor = locked.attachEditor()
        editor.renameFile()
        let input = editor.surface.documentNameField
        input.stringValue = newTitle
        (input.currentEditor() as? NSTextView)?.string = newTitle
        editor.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: input))
        let renameDeadline = Date().addingTimeInterval(6)
        while locked.fileURL?.standardizedFileURL != localCopy && Date() < renameDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.025))
        }
        try expect(input.isHidden && editor.surface.documentName.accessibilityLabel() == newTitle &&
                   editor.surface.status.stringValue.contains("本地导图库"), "Toolbar and destination after renaming a read-only attachment")
        var reopened = Workbook()
        _ = try XMindFile(data: Data(contentsOf: localCopy), workbook: &reopened)
        let sourceAfterRename = try Data(contentsOf: attachment)
        try expect(locked.fileURL?.standardizedFileURL == localCopy && reopened.sheets[0].root.title == "改名前的最新内容"
                   && sourceAfterRename == original && files().first?.url == localCopy,
                   "Naming a read-only attachment opens the writable, current copy and records it in Recents")
    }

    private static func verifyRecentSidebar(at folder: URL) throws {
        let controller = NSDocumentController.shared
        let library = try MindDocument.localLibrary()
        let id = mapID()
        let first = folder.appendingPathComponent(id + "-上新.xmind")
        let second = folder.appendingPathComponent(id + "-复盘.xmind")
        let draftName = "侧栏草稿-" + id
        let savedDraft = library.appendingPathComponent(draftName + ".xmind")
        defer { [first, second, savedDraft].forEach { try? FileManager.default.removeItem(at: $0) } }
        for url in [first, second] {
            let book = Workbook(sheets: [newSheet("画布", root: newTopic(url.lastPathComponent))])
            try XMindFile().encode(book).write(to: url, options: .withoutOverwriting)
            RecentDocuments.record(url)
        }
        guard let doc = try controller.openUntitledDocumentAndDisplay(true) as? MindDocument,
              let initial = doc.windowControllers.first as? EditorController, let window = initial.window else {
            throw Failure("Missing editor for recent navigation")
        }
        defer { (window.windowController?.document as? MindDocument)?.close() }
        let frame = window.frame, number = window.windowNumber
        let visibleCount = NSApp.windows.filter { $0.isVisible && $0.windowController is EditorController }.count
        initial.toggleOutline()
        initial.showRecentDocuments()
        guard let panel = initial.surface.recentSidebar else { throw Failure("Missing recent sidebar") }
        try expect(panel.isDescendant(of: initial.surface.sidebar) && panel.window === window &&
                   panel.frame.width < 230 && !initial.surface.canvas.isHidden, "Recents share the editor sidebar and canvas")
        func waitForFile(_ url: URL) throws -> EditorController {
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline {
                if let editor = window.windowController as? EditorController,
                   (editor.document as? MindDocument)?.fileURL?.standardizedFileURL == url.standardizedFileURL {
                    try expect(window.isVisible && window.windowNumber == number && window.frame == frame &&
                        NSApp.windows.filter { $0.isVisible && $0.windowController is EditorController }.count == visibleCount,
                        "Opening a card keeps the same native window, frame and window count")
                    return editor
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.025))
            }
            throw Failure("Recent navigation did not open " + url.lastPathComponent)
        }
        initial.addChild()
        panel.onOpen?(first)
        guard let input = initial.surface.documentNameField.currentEditor() as? NSTextView else {
            throw Failure("An unsaved draft must be named in place before switching")
        }
        _ = initial.control(initial.surface.documentNameField, textView: input, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        try expect(initial.document as? MindDocument === doc && doc.fileURL == nil && doc.isDocumentEdited && window.attachedSheet == nil,
                   "Escape keeps the draft and cancels the switch without a dialog")
        panel.onOpen?(first)
        guard let naming = initial.surface.documentNameField.currentEditor() as? NSTextView else { throw Failure("Missing draft name") }
        naming.string = draftName
        _ = initial.control(initial.surface.documentNameField, textView: naming, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let a = try waitForFile(first)
        try expectRootAtActualSize(a)
        let saved = MindDocument()
        try saved.read(from: savedDraft, ofType: type)
        try expect(saved.workbook.sheets[0].root.children().count == 1 && a.surface.recentSidebar === panel,
                   "Naming preserves the draft's contents and the recent list")
        panel.onOpen?(first)
        try expect(window.windowController === a, "The current document's card reuses its editor")
        a.renameTopic()
        guard let typing = window.firstResponder as? NSTextView else { throw Failure("Missing pending topic editor") }
        typing.string = "侧栏切换前正在输入的内容"
        panel.onOpen?(second)
        let b = try waitForFile(second)
        try expectRootAtActualSize(b)
        try saved.read(from: first, ofType: type)
        try expect(saved.workbook.sheets[0].root.title == "侧栏切换前正在输入的内容" &&
                   (b.document as? MindDocument)?.history.canUndo == false, "Switching saves inline text and isolates document undo")
        b.surface.outlineTab.performClick(nil)
        try expect(!b.surface.showsRecents && !b.surface.search.isHidden && panel.isHidden, "Outline replaces recents in the same sidebar")
        b.toggleOutlineView()
        b.surface.recentFiles.performClick(nil)
        try expect(b.surface.showsRecents && b.surface.isOutlineMode && !b.surface.outline.isHiddenOrHasHiddenAncestor,
                   "The recent sidebar also works alongside the full outline")
    }

    private static func verifySheetTabs(at folder: URL) throws {
        let titles = ["专题课", "杜邦分析", "画布 3", "画布 4", "画布 5", "如果画布名称过长也能双击修改完整名称"]
        let file = folder.appendingPathComponent("sheet-tabs-" + mapID() + ".xmind")
        defer { try? FileManager.default.removeItem(at: file) }
        try XMindFile().encode(Workbook(sheets: titles.map { newSheet($0) })).write(to: file)
        guard let document = try NSDocumentController.shared.makeDocument(withContentsOf: file, ofType: type) as? MindDocument else {
            throw Failure("Could not open the six-sheet workbook")
        }
        defer { document.close() }
        document.makeWindowControllers()
        document.showWindows()
        guard let editor = document.windowControllers.first as? EditorController, let window = editor.window else {
            throw Failure("Missing sheet tab window")
        }
        let surface = editor.surface
        surface.layoutSubtreeIfNeeded()
        guard let strip = surface.tabButtons.first?.enclosingScrollView else { throw Failure("Missing scrollable sheet tabs") }
        try expect(surface.status.isHidden && surface.status.stringValue.isEmpty, "The idle map footer has no gesture instructions")
        try expect(surface.tabButtons.map(\.title) == titles &&
                   surface.tabButtons.allSatisfy { !$0.isHidden && strip.documentVisibleRect.contains($0.frame) },
                   "All six sheet titles are directly visible in workbook order")
        try expectRootAtActualSize(editor)
        try verifyWheelPanning(in: surface.canvas)
        surface.tabButtons[1].performClick(nil)
        try expect(editor.sheetIndex == 1, "Clicking the second tab selects its sheet")
        try expectRootAtActualSize(editor)
        surface.canvas.zoomBy(1.5)
        surface.tabButtons[1].performClick(nil)
        editor.refresh()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        try expect(surface.canvas.zoom == 1.5, "The current sheet keeps manual zoom through a click and refresh")

        let extra = (1...12).map { newSheet("较长的工作画布名称 \($0)") }
        document.change("增加验收画布") { $0.sheets.append(contentsOf: extra); return true }
        window.setContentSize(CGSize(width: 810, height: 480))
        surface.layoutSubtreeIfNeeded()
        guard let last = surface.tabButtons.last, let row = strip.documentView else { throw Failure("Missing last tab") }
        try expect(row.frame.width > strip.contentSize.width && strip.frame.maxX <= surface.tabPlus.frame.minX &&
                   surface.tabPlus.frame.maxX < surface.zoomOut.frame.minX, "Overflow leaves Add and Zoom available")
        row.scrollToVisible(last.frame)
        editor.refresh()
        try expect(strip.documentVisibleRect.contains(last.frame), "Scrolling to distant tabs survives a document refresh")
        last.performClick(nil)
        try expect(editor.sheetIndex == titles.count + extra.count - 1, "An overflow tab switches to the correct sheet")
        surface.tabPlus.performClick(nil)
        guard let added = surface.tabButtons.last else { throw Failure("Missing new sheet tab") }
        try expect(editor.sheetIndex == surface.tabButtons.count - 1 && strip.documentVisibleRect.contains(added.frame),
                   "Adding a sheet reveals its selected tab")
        editor.renameSheet()
        try expect(!surface.tabNameField.isHidden && strip.documentVisibleRect.contains(surface.tabNameField.frame),
                   "Inline renaming stays visible inside the scrolled tab strip")
        editor.deleteSheet()
        try expectRootAtActualSize(editor)
        print("PASS: Expanded sheet tabs, overflow, inline rename, and 100% root-centered navigation")
    }

    private static func verifyBoundarySpacing(at folder: URL) throws {
        var upper = newTopic("选款验证")
        let lastUpper = newTopic("子主题 3")
        upper.setChildren(["目标人群", "购买场景", "竞品差异", "子主题 1", "子主题 2"].map(newTopic) + [lastUpper])
        var lower = newTopic("上市节奏")
        let lowerChildren = ["素材预热", "首轮试卖", "达标放量"].map(newTopic)
        lower.setChildren(lowerChildren)
        let boundary: MapObject = ["id": "launch-check", "range": "(0,2)", "class": "boundary", "title": "上市检查"]
        var root = newTopic("新品上市")
        root["structureClass"] = MapLayout.right.rawValue
        root.setChildren([upper, lower])

        func scene(_ root: MapObject) -> MapScene {
            MapScene(sheet: newSheet("外框间距", root: root), expanded: []) { _ in nil }
        }

        let plain = scene(root)
        lower["boundaries"] = [boundary]
        root.setChildren([upper, lower])
        let framed = scene(root)
        guard let plainAbove = plain.byID[lastUpper.id]?.rect, let plainBelow = plain.byID[lowerChildren[0].id]?.rect,
              let above = framed.byID[lastUpper.id]?.rect, let framedBoundary = framed.boundaries.first else {
            throw Failure("Missing neighboring branches for the boundary spacing fixture")
        }
        let ordinaryGap = plainBelow.minY - plainAbove.maxY
        try expect(ordinaryGap >= 34 && framedBoundary.titleRect.minY - above.maxY >= ordinaryGap - 0.5,
                   "An outer frame and its title keep the ordinary separation from the previous subtree")
        let workbook = Workbook(sheets: [newSheet("外框间距", root: root)])
        try XMindFile().encode(workbook).write(to: folder.appendingPathComponent("outer-frame-spacing.xmind"), options: .atomic)

        lower["boundaries"] = [boundary.merging(["title": ""]) { _, title in title }]
        root.setChildren([upper, lower])
        try expect(scene(root).nodes.map(\.rect) == framed.nodes.map(\.rect),
                   "An empty name reserves room for the inline title and avoids jumping when named")
        lower["branch"] = "folded"
        root.setChildren([upper, lower])
        let folded = scene(root)
        lower["boundaries"] = nil
        root.setChildren([upper, lower])
        try expect(folded.boundaries.isEmpty && folded.nodes.map(\.rect) == scene(root).nodes.map(\.rect),
                   "A hidden frame and its children take no space when folded")

        let before = newTopic("前一个主题"), after = newTopic("后一个主题")
        let members = [newTopic("素材"), newTopic("库存")]
        var branch = newTopic("上线检查")
        branch.setChildren([before] + members + [after])
        branch["boundaries"] = [boundary.merging(["range": "(1,2)"]) { _, range in range }]
        root.setChildren([branch])
        let siblingScene = scene(root)
        guard let frame = siblingScene.boundaries.first, let first = siblingScene.byID[before.id]?.rect,
              let second = siblingScene.byID[members[0].id]?.rect, let third = siblingScene.byID[members[1].id]?.rect,
              let fourth = siblingScene.byID[after.id]?.rect else { throw Failure("Missing same-parent boundary fixture") }
        try expect(frame.titleRect.minY - first.maxY >= 11.5 && fourth.minY - frame.rect.maxY >= 11.5 &&
                   abs(third.minY - second.maxY - 12) < 0.5, "Only the outside of a sibling range reserves extra room")

        let right = newTopic("右侧主题")
        root["structureClass"] = MapLayout.balanced.rawValue
        root.setChildren([right, before] + members + [after])
        root["mozhiRightTopicCount"] = 1
        root["boundaries"] = [boundary.merging(["range": "(2,3)"]) { _, range in range }]
        let balanced = scene(root)
        guard let reversedFrame = balanced.boundaries.first, let top = balanced.byID[after.id]?.rect,
              let bottom = balanced.byID[before.id]?.rect else { throw Failure("Missing reversed sibling ranges") }
        try expect(reversedFrame.titleRect.minY - top.maxY >= 34.5 && bottom.minY - reversedFrame.rect.maxY >= 34.5,
                   "The left side of a balanced map reserves space in its display order")

        root.setChildren([before, after])
        root["boundaries"] = [boundary.merging(["range": "(0,0)", "title": "上架前统一核对素材库存价格和客服口径"]) { _, value in value }]
        for (layout, gap) in [(MapLayout.down, 36.0), (.timeline, 38.0)] {
            root["structureClass"] = layout.rawValue
            let horizontal = scene(root)
            guard let frame = horizontal.boundaries.first, let neighbor = horizontal.byID[after.id]?.rect else {
                throw Failure("Missing horizontal boundary layout fixture")
            }
            try expect(frame.titleRect.maxX > frame.rect.maxX && neighbor.minX - frame.titleRect.maxX >= gap - 0.5,
                       "A long title keeps the next \(layout.title) branch clear")
        }
    }

    private static func verifyContainers(at folder: URL) throws {
        let modern = try Data(contentsOf: folder.appendingPathComponent("modern-original.xmind"))
        var workbook = Workbook()
        let input = try XMindFile(data: modern, workbook: &workbook)
        try expect(workbook.sheets.count == 2, "Modern workbook sheet count")
        try expect(workbook.sheets[0].root.children("detached").count == 1, "Detached topic parsed")
        try expect(workbook.sheets[0].root.children("summary").count == 1, "Summary topic parsed")
        workbook.edit("left", in: 0) { $0["title"] = "兼容性已验证" }
        workbook.edit("root-a", in: 0) { $0["branch"] = "folded" }
        let written = try input.encode(workbook)
        try written.write(to: folder.appendingPathComponent("modern-edited.xmind"))
        var reopened = Workbook()
        _ = try XMindFile(data: written, workbook: &reopened)
        try expect(reopened.topic("left", in: 0)?.title == "兼容性已验证", "Modern edit survived save")
        try expect(reopened.sheets[0].root.isFolded, "Fold state survived save")
        try expect(reopened.topic("left", in: 0)?.noteText == "原文件备注\n", "Existing note is unchanged")
        try expect(reopened.topic("left", in: 0)?["notes"] as? [String: Any] != nil, "Rich note record remains")
        try expect(reopened.sheets[0].relationships.first?.title == "有关", "Relationship is unchanged")
        let oldArchive = try ZipArchive(modern)
        let newArchive = try ZipArchive(written)
        for name in oldArchive.names where name != "content.json" {
            let old = try oldArchive.read(name, limit: 100_000)
            let new = try newArchive.read(name, limit: 100_000)
            try expect(old == new, "Modern archive entry \(name) retained byte-for-byte")
        }

        let legacy = try Data(contentsOf: folder.appendingPathComponent("legacy-original.xmind"))
        let legacyInput = try XMindFile(data: legacy, workbook: &workbook)
        try expect(legacyInput.isLegacy, "Legacy detected")
        try expect(workbook.topic("legacy-child", in: 0)?.noteText == "旧版备注", "Legacy note parsed")
        workbook.edit("legacy-child", in: 0) { $0["title"] = "旧版已改"; $0["labels"] = ["新标签"] }
        let child = newTopic("新增旧版主题")
        workbook.insert([child], after: "legacy-child", in: 0, sibling: true)
        guard let span = workbook.annotationSpan(for: ["legacy-child", child.id], in: 0) else {
            throw Failure("Legacy sibling range")
        }
        let summaryID = workbook.addSummary(span, in: 0)
        let boundaryID = workbook.addBoundary(span, in: 0)
        let paths = RelationshipControls(first: CGPoint(x: 48, y: -24), second: CGPoint(x: 75, y: 18))
        workbook.sheets[0]["relationships"] = [[
            "id": "legacy-link", "class": "relationship", "end1Id": "legacy-child", "end2Id": child.id, "controlPoints": paths.data
        ] as MapObject]
        let legacyWritten = try legacyInput.encode(workbook)
        try legacyWritten.write(to: folder.appendingPathComponent("legacy-edited.xmind"))
        let legacyReopened = try XMindFile(data: legacyWritten, workbook: &reopened)
        try expect(legacyReopened.isLegacy, "Output remains Legacy")
        try expect(reopened.topic("legacy-child", in: 0)?.labels == ["新标签"], "Legacy label round-trip")
        try expect(reopened.topic(child.id, in: 0)?.title == "新增旧版主题", "Legacy topic round-trip")
        try expect(reopened.topic(summaryID, in: 0)?.title == "概要" &&
                   (reopened.sheets[0].root["boundaries"] as? [MapObject])?.first?.id == boundaryID,
                   "New legacy summary and boundary serialize into missing XML containers")
        let legacyLink = reopened.sheets[0].relationships.first { $0.id == "legacy-link" }
        try expect(legacyLink.flatMap { RelationshipControls.point(in: $0, at: 1) } == paths.second,
                   "Legacy control shape survives save and reopen")
        let legacyArchive = try ZipArchive(legacyWritten)
        let xml = String(data: try legacyArchive.read("content.xml", limit: 100_000) ?? Data(), encoding: .utf8) ?? ""
        try expect(xml.contains("style-1") && xml.contains("旧版富文本") && xml.contains("timestamp=\"1010\""),
                   "Legacy unknown attributes and rich notes are retained")
        let legacyAttachment = try legacyReopened.attachmentData(at: "attachments/fixture.txt")
        try expect(legacyAttachment == Data("unchanged attachment".utf8), "Legacy attachment preserved")

        let parsed = Workbook.pasteTopics("父主题\n\t子主题\n另一个主题", maxDepth: 12)
        try expect(parsed.count == 2 && parsed[0].children().first?.title == "子主题", "Indented paste hierarchy")
    }

    private static func verifyTimeline(at folder: URL) throws {
        var root = newTopic("项目时间轴")
        root["structureClass"] = MapLayout.timeline.rawValue
        var first = newTopic("准备")
        var second = newTopic("上线")
        let third = newTopic("复盘")
        let briefing = newTopic("确认目标")
        let release = newTopic("发布与检查")
        first.setChildren([briefing, newTopic("拆分任务")])
        second.setChildren([release])
        let eventIDs = [first.id, second.id, third.id]
        root.setChildren([first, second, third])
        var workbook = Workbook(sheets: [newSheet("时间轴验收", root: root)])
        guard let span = workbook.annotationSpan(for: [first.id, second.id], in: 0) else {
            throw Failure("Timeline annotation span")
        }
        _ = workbook.addSummary(span, in: 0)
        _ = workbook.addBoundary(span, in: 0)
        let scene = MapScene(sheet: workbook.sheets[0], expanded: []) { _ in nil }
        let events = eventIDs.compactMap { scene.byID[$0] }
        try expect(events.count == 3 && events.map(\.rect.minX) == events.map(\.rect.minX).sorted() &&
                   events.allSatisfy { $0.parent == root.id && $0.rect.midY == 0 },
                   "Timeline milestones stay ordered on a horizontal axis with their original parent")
        let axis = scene.edges.filter { $0.to.map(eventIDs.contains) == true }
        try expect(axis.map(\.from) == [root.id, first.id, second.id], "Timeline edges connect consecutive milestones")
        try expect((scene.byID[briefing.id]?.rect.midY ?? 0) < 0 && (scene.byID[release.id]?.rect.midY ?? 0) < 0 &&
                   scene.boundaries.count == 1 && scene.summaryBrackets.count == 1,
                   "Timeline detail branches are above the axis by default and support annotations")
        let written = try XMindFile().encode(workbook)
        try written.write(to: folder.appendingPathComponent("墨枝时间轴验收.xmind"), options: .atomic)
        var reopened = Workbook()
        _ = try XMindFile(data: written, workbook: &reopened)
        try expect(reopened.sheets[0].root.mapLayout == .timeline &&
                   reopened.sheets[0].root.children().map(\.id) == eventIDs,
                   "The timeline structure and order survive saving and reopening")
        reopened.edit(root.id, in: 0) { $0["structureClass"] = "org.xmind.ui.timeline.horizontal.down" }
        let imported = MapScene(sheet: reopened.sheets[0], expanded: []) { _ in nil }
        try expect(imported.layout == .timeline && (imported.byID[briefing.id]?.rect.midY ?? 0) > 0,
                   "Imported horizontal timelines with an explicit lower lane are recognized")
    }

    private static func verifyInlineFileNaming() throws {
        let controller = NSDocumentController.shared
        guard let doc = try controller.openUntitledDocumentAndDisplay(true) as? MindDocument,
              let editor = doc.windowControllers.first as? EditorController, let window = editor.window else {
            throw Failure("Could not open an untitled naming fixture")
        }
        defer { doc.close() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        editor.surface.documentName.performClick(nil)
        let field = editor.surface.documentNameField
        guard let input = field.currentEditor() as? NSTextView else { throw Failure("The header name field did not receive focus") }
        try expect(editor.surface.documentName.alignment == .center && field.alignment == .center && input.alignment == .center,
                   "The file name, placeholder, and active field editor share centered alignment")
        try expect(!field.isHidden && editor.surface.documentName.isHidden && window.attachedSheet == nil,
                   "Double-clicking the name activates editing inside the toolbar")
        input.string = "取消的名称"
        _ = editor.control(field, textView: input, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        try expect(field.isHidden && doc.fileURL == nil, "Escape cancels the first name without writing a file")

        editor.surface.documentName.performClick(nil)
        guard let activeInput = field.currentEditor() as? NSTextView else { throw Failure("The header name field cannot be reopened") }
        let name = "原位命名-" + UUID().uuidString.prefix(8)
        activeInput.string = name
        _ = editor.control(field, textView: activeInput, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let url = try MindDocument.localLibrary().appendingPathComponent(name).appendingPathExtension("xmind")
        try expect(doc.fileURL == url && window.attachedSheet == nil && field.isHidden,
                   "The first name immediately saves to the local folder without an additional panel")
        var reopened = Workbook()
        _ = try XMindFile(data: Data(contentsOf: url), workbook: &reopened)
        try expect(reopened.sheets[0].root.title == doc.workbook.sheets[0].root.title,
                   "The newly named XMind file can be reopened")
        let duplicate = MindDocument()
        var conflict: Error?
        duplicate.renameFile(to: name) { conflict = $0 }
        try expect(conflict != nil && duplicate.fileURL == nil, "A name collision does not replace the existing file")
        duplicate.close()

        let updatedTitle = "命名后自动保存"
        editor.canvasRename(doc.workbook.sheets[0].root.id, to: updatedTitle)
        let deadline = Date().addingTimeInterval(9)
        while doc.hasUnautosavedChanges && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        _ = try XMindFile(data: Data(contentsOf: url), workbook: &reopened)
        try expect(reopened.sheets[0].root.title == updatedTitle,
                   "In-place autosave updates the file created by inline naming")
    }

    private static func verifyEditor(at folder: URL) throws {
        let controller = NSDocumentController.shared
        guard let doc = try controller.openUntitledDocumentAndDisplay(true) as? MindDocument,
              let editor = doc.windowControllers.first as? EditorController,
              let window = editor.window else { throw Failure("Native document controller could not open a window") }
        doc.useExample()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.09))
        window.makeFirstResponder(editor.surface.canvas)
        try expect(doc.workbook.sheets.count == 2, "AppKit editor opened the two-sheet example")
        editor.surface.layoutSubtreeIfNeeded()
        editor.fit()
        try expect(editor.surface.documentName.frame.midY == editor.surface.child.frame.midY &&
                   editor.surface.canvas.frame.minY == 42, "The window title and tools share one header row")
        try expect(editor.surface.canvas.frame.maxX == editor.surface.bounds.maxX, "The canvas uses the freed right edge")
        let layoutButton = editor.surface.layoutChoice
        let layoutTitle = doc.workbook.sheets[0].root.mapLayout.title
        try expect(layoutButton.imagePosition == .imageOnly && layoutButton.toolTip == "更改导图布局 · \(layoutTitle)",
                   "The layout icon keeps the current layout in its tooltip (\(layoutButton.toolTip ?? "missing"), expected \(layoutTitle))")
        try verifyAIClipboard(in: editor.surface, window: window, folder: folder)
        try verifyWindowZoom(window, surface: editor.surface)
        try verifyNightMode(editor: editor, folder: folder)
        try verifyLiveTopicSizing(editor, document: doc, in: window)
        try verifyRightPan(editor, in: window)
        try verifyOutlineView(editor, document: doc, in: window, folder: folder)
        try verifyInlineSheetName(editor, document: doc, in: window)
        try capture(editor.surface, at: folder.appendingPathComponent("editor-preview.png"))
        let rootID = doc.workbook.sheets[0].root.id
        let initialCount = doc.workbook.sheets[0].root.children().count
        let beforeAdd = editor.surface.canvas.scene?.nodes.filter { $0.depth == 1 } ?? []
        let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, characters: "\t",
                                   charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
        editor.surface.canvas.keyDown(with: tab)
        let addedID = editor.activeTopicID
        try expect(addedID != rootID && doc.workbook.sheets[0].root.children().count == initialCount + 1,
                   "Tab adds a real child to the selected root")
        for node in beforeAdd {
            let current = editor.surface.canvas.scene?.byID[node.id]
            try expect(current?.direction == node.direction && current?.color == node.color,
                       "Adding a branch keeps existing sides and colors")
        }
        let generatedTitle = doc.workbook.topic(addedID, in: 0)?.title
        try expect(generatedTitle == "分支主题 1", "Root additions use distinguishable names")
        try expect(editor.activeTopicIDs == [addedID] && inlineField(in: editor) == nil &&
                   window.firstResponder === editor.surface.canvas, "Tab selects a new branch without editing")
        let siblingKey = key(.keyDown, "r", code: 36, in: window)
        editor.surface.canvas.keyDown(with: siblingKey)
        let siblingID = editor.activeTopicID
        try expect(siblingID != addedID && doc.workbook.sheets[0].root.children().contains { $0.id == siblingID } &&
                   inlineField(in: editor) == nil, "Return selects a new sibling without editing")
        doc.history.undo()
        editor.canvasSelected(addedID)
        let canvas = editor.surface.canvas
        canvas.fit()
        RunLoop.main.run(until: Date().addingTimeInterval(0.18))
        try captureTopic(editor, id: addedID, at: folder.appendingPathComponent("topic-selected.png"))
        canvas.keyDown(with: key(.keyDown, " ", code: 49, in: window))
        canvas.keyUp(with: key(.keyUp, " ", code: 49, in: window))
        guard let field = inlineField(in: editor) else {
            throw Failure("Space did not open the inline title editor")
        }
        try expect(field.alignment == .center, "The branch name is centered while typing")
        try captureTopic(editor, id: addedID, at: folder.appendingPathComponent("topic-editing.png"))
        if let native = field.currentEditor() as? NSTextView { native.string = "编辑回读" }
        else { field.stringValue = "编辑回读" }
        editor.commitPending()
        try expect(doc.workbook.topic(addedID, in: 0)?.title == "编辑回读", "Inline editor commits title")
        let topicStyle = canvas.scene?.byID[addedID]?.displayText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        try expect(topicStyle?.alignment == .center, "Branch titles also use centered alignment after wrapping")
        try expect(doc.isDocumentEdited, "AppKit reports unsaved document changes")
        doc.history.undo()
        try expect(doc.workbook.topic(addedID, in: 0)?.title == generatedTitle, "Document undo")
        doc.history.redo()
        try expect(doc.workbook.topic(addedID, in: 0)?.title == "编辑回读", "Document redo")
        let context = editor.canvasMenu(for: addedID)
        func openDetail(_ name: String, in menu: NSMenu) throws -> TopicInspector {
            guard let item = menu.item(withTitle: name), let action = item.action,
                  NSApp.sendAction(action, to: item.target, from: item), let panel = editor.surface.topicInspector else {
                throw Failure("Missing topic editor: " + name)
            }
            return panel
        }
        let note = try openDetail("笔记", in: context)
        try expect(window.attachedSheet == nil && window.firstResponder === note.note && note.window === window,
                   "Notes are edited over the canvas in the document window")
        note.note.string = "备注已回读"
        note.apply.performClick(nil)
        let labels = try openDetail("标签", in: context)
        labels.input.currentEditor()?.string = "样机、已验证"
        labels.apply.performClick(nil)
        guard let links = context.item(withTitle: "链接")?.submenu else { throw Failure("Missing link types") }
        let web = try openDetail("网页", in: links)
        web.input.currentEditor()?.string = "https://example.org/"
        web.apply.performClick(nil)
        try expect(editor.surface.topicInspector == nil, "Applying metadata closes the temporary editor")
        let savedTopic = doc.workbook.topic(addedID, in: 0)
        try expect(savedTopic?.noteText == "备注已回读" && Set(savedTopic?.labels ?? []) == ["样机", "已验证"] &&
                   savedTopic?.link == "https://example.org/", "Topic metadata remains editable")
        let branch = doc.workbook.sheets[0].root.children()[0]
        editor.canvasMoved(addedID, onto: branch.id, placement: .inside)
        try expect(doc.workbook.topic(branch.id, in: 0)?.children().last?.id == addedID, "Move under a different parent")
        editor.canvasSelected(branch.id)
        editor.foldTopic()
        try expect(editor.surface.canvas.scene?.byID[addedID] == nil, "Branch hides children when folded")
        editor.foldTopic()
        try expect(editor.surface.canvas.scene?.byID[addedID] != nil, "Branch shows children after expanding")
        try verifyFoldControl(editor: editor, branchID: branch.id)
        editor.startRelationship()
        editor.canvasSelected(addedID)
        try expect(doc.workbook.sheets[0].relationships.count == 1, "Relationship tool inserts an edge")
        let floatingID = try verifyGestures(editor: editor, document: doc, branchID: branch.id, childID: addedID, folder: folder)
        let curvedID = try verifyAnnotations(editor: editor, document: doc, branchID: branch.id, folder: folder)
        editor.fit()
        let png = try editor.surface.canvas.export("png")
        try expect(NSImage(data: png) != nil, "PNG export decodes")
        try png.write(to: folder.appendingPathComponent("map-export.png"))
        let pdf = try editor.surface.canvas.export("pdf")
        try expect(PDFDocument(data: pdf)?.pageCount == 1, "PDF export has one page")
        try pdf.write(to: folder.appendingPathComponent("map-export.pdf"))
        let markdown = doc.workbook.markdown()
        try expect(markdown.contains("备注已回读") && markdown.contains("# 会上待定"), "Markdown includes notes and second sheet")
        try Data(markdown.utf8).write(to: folder.appendingPathComponent("map-export.md"))
        let file = folder.appendingPathComponent("墨枝互通测试.xmind")
        var didSave = false
        var saveError: Error?
        doc.save(to: file, ofType: type, for: .saveAsOperation) { error in
            saveError = error
            didSave = true
        }
        let deadline = Date().addingTimeInterval(4)
        while !didSave && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        if let saveError { throw saveError }
        try expect(didSave && !doc.isDocumentEdited, "Native atomic save marks document clean")
        let reopened = try controller.makeDocument(withContentsOf: file, ofType: type) as? MindDocument
        try expect(reopened?.workbook.topic(addedID, in: 0)?.noteText == "备注已回读", "Native saved file reopens")
        try expect(reopened?.workbook.sheets[0].root.children("detached").contains(where: { $0.id == floatingID }) == true,
                   "Double-clicked floating topic survives native save and reopen")
        try expect(reopened?.workbook.sheets[0].root.rightTopicCount == doc.workbook.sheets[0].root.rightTopicCount,
                   "Explicit branch sides survive native save and reopen")
        let annotatedBranch = reopened?.workbook.topic(branch.id, in: 0)
        try expect(annotatedBranch?.children("summary").count == 1 &&
                   (annotatedBranch?["boundaries"] as? [MapObject])?.map(\.title) == ["上新分组"],
                   "The inline boundary name and summary survive native save and reopen")
        let curved = reopened?.workbook.sheets[0].relationships.first { $0.id == curvedID }
        try expect(curved?.title == "依赖关系" && curved.flatMap { RelationshipControls.point(in: $0, at: 1) } != nil,
                   "The inline relationship title and its control points survive save and reopen")
        reopened?.close()
        try verifyAutosaveAndExport(document: doc, editor: editor, file: file, topicID: addedID, folder: folder)

        window.setContentSize(CGSize(width: 810, height: 480))
        editor.surface.layoutSubtreeIfNeeded()
        try expect(editor.surface.insertContent.frame.maxX < editor.surface.layoutChoice.frame.minX &&
                   editor.surface.aiConnection.frame.maxX < editor.surface.share.frame.minX &&
                   editor.surface.share.frame.maxX < editor.surface.bounds.maxX,
                   "All toolbar groups fit in one row at the minimum window width")
        editor.fit()
        try capture(editor.surface, at: folder.appendingPathComponent("editor-narrow.png"))
        doc.close()

        let start = ProcessInfo.processInfo.systemUptime
        let large = folder.appendingPathComponent("large-3021.xmind")
        let bigDocument = try controller.makeDocument(withContentsOf: large, ofType: type) as? MindDocument
        bigDocument?.makeWindowControllers()
        let bigEditor = bigDocument?.windowControllers.first as? EditorController
        try expect(bigEditor?.surface.canvas.scene?.nodes.count == 3_021, "3,021 topics were placed in canvas")
        let milliseconds = Int((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        print("3,021 topics loaded and laid out in \(milliseconds) ms")
        if let bigEditor, let scene = bigEditor.surface.canvas.scene,
           let root = scene.byID[scene.rootID], let target = scene.nodes.first(where: { $0.parent == root.id }) {
            let canvas = bigEditor.surface.canvas
            try expectRootAtActualSize(bigEditor)
            canvas.zoomBy(1.2)
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            try expect(canvas.zoom == 1.2, "Opening a large file never overrides an immediate manual zoom")
            canvas.fit()
            try expect(canvas.zoom < 1 && canvas.bounds.contains(canvas.viewport(scene.bounds)),
                       "Explicit Fit still shows the entire large map")
            let start = ProcessInfo.processInfo.systemUptime
            bigEditor.canvasConnect(from: root.id, to: target.id)
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1_000
            try expect(bigEditor.surface.canvas.scene?.byID[root.id]?.displayText === root.displayText &&
                       bigEditor.surface.canvas.scene?.relationships.count == 1,
                       "Adding a relationship keeps the existing topic layout")
            print(String(format: "Relationship inserted on a 3,021-topic map in %.1f ms", elapsed))
            bigDocument?.history.undo()
            try expect(bigEditor.surface.canvas.scene?.relationships.isEmpty == true,
                       "Relationship-only undo updates the current map")
            bigEditor.canvasCreatedTopic(at: CGPoint(x: 0, y: -130))
            let freeID = bigEditor.activeTopicID
            canvas.centerOnRoot()
            bigEditor.window?.orderFront(nil)
            guard let floating = canvas.scene?.byID[freeID] else { throw Failure("Large map lacks a free topic") }
            let frame = canvas.viewport(floating.rect)
            let grab = CGPoint(x: frame.midX, y: frame.midY)
            canvas.mouseDown(with: mouse(.leftMouseDown, at: grab, in: canvas))
            canvas.displayIfNeeded()
            var timings: [Double] = []
            for step in 1...32 {
                let at = CGPoint(x: grab.x + CGFloat(step) * 2, y: grab.y + 4)
                let began = ProcessInfo.processInfo.systemUptime
                canvas.mouseDragged(with: mouse(.leftMouseDragged, at: at, in: canvas))
                canvas.displayIfNeeded()
                timings.append((ProcessInfo.processInfo.systemUptime - began) * 1_000)
                try expect(canvas.displayedTopicRect(for: freeID).map {
                    hypot($0.midX - floating.rect.midX - CGFloat(step) * 2, $0.midY - floating.rect.midY - 4) < 0.01
                } == true, "The free topic follows every event on a large map")
            }
            canvas.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: grab.x + 64, y: grab.y + 4), in: canvas))
            print(String(format: "PASS: 32 native drag updates on a 3,022-topic map, median %.1f ms, p95 %.1f ms",
                         timings.sorted()[16], timings.sorted()[30]))
            guard let free = canvas.scene?.byID[freeID], let hub = canvas.scene?.byID[root.id] else {
                throw Failure("Missing nodes for the large-map attachment")
            }
            let source = canvas.viewport(free.rect), hubFrame = canvas.viewport(hub.rect)
            canvas.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: source.midX, y: source.midY), in: canvas))
            var dockingTimes: [Double] = []
            for step in 0..<24 {
                let at = CGPoint(x: hubFrame.maxX + 19 + CGFloat(step), y: hubFrame.midY)
                let began = ProcessInfo.processInfo.systemUptime
                canvas.mouseDragged(with: mouse(.leftMouseDragged, at: at, in: canvas))
                canvas.displayIfNeeded()
                dockingTimes.append((ProcessInfo.processInfo.systemUptime - began) * 1_000)
                try expect(canvas.visibleInsertion?.target == root.id, "The large map keeps its live insertion marker")
            }
            canvas.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: hubFrame.maxX + 42, y: hubFrame.midY), in: canvas))
            try expect(canvas.scene?.byID[freeID]?.parent == root.id, "Large-map attachment uses the visible branch tip")
            print(String(format: "PASS: 24 native attachment updates on 3,022 topics, first %.1f ms, p95 %.1f ms",
                         dockingTimes[0], dockingTimes.sorted()[22]))
        }
        bigDocument?.close()
    }

    private static func verifyGestures(editor: EditorController, document: MindDocument, branchID: String,
                                       childID: String, folder: URL) throws -> String {
        let canvas = editor.surface.canvas
        func settle() {
            canvas.fit()
            RunLoop.main.run(until: Date().addingTimeInterval(0.19))
        }
        settle()
        guard let initial = canvas.scene, let original = initial.byID[branchID] else {
            throw Failure("Drag fixture lacks a branch")
        }
        let firstBlank = CGPoint(x: initial.bounds.midX - 30, y: initial.bounds.minY - 65)
        try drag(canvas, node: branchID, to: firstBlank)
        let float = document.workbook.sheets[0].root.children("detached").first { $0.id == branchID }
        try expect(float?.children().contains(where: { $0.id == childID }) == true,
                   "Drag to blank space detaches the whole subtree")
        try expect(document.workbook.sheets[0].relationships.count == 1, "Detaching preserves relationships")
        try expect(canvas.scene?.byID[branchID]?.color == original.color, "Detaching preserves branch color")
        let firstPosition = float?["position"] as? [String: Double]
        try expect(abs((firstPosition?["x"] ?? 1_000) - (firstBlank.x - original.rect.width / 2)) < 2,
                   "Detached topic stays under the pointer")

        settle()
        guard let detached = canvas.scene else { throw Failure("Floating layout disappeared") }
        guard let floating = detached.byID[branchID], let child = detached.byID[childID] else {
            throw Failure("Missing floating subtree")
        }
        let childPoint = canvas.viewport(child.rect)
        canvas.mouseMoved(with: mouse(.mouseMoved, at: CGPoint(x: childPoint.midX, y: childPoint.midY), in: canvas))
        try expect(editor.activeTopicID == childID, "Hover selects an attached topic without a click")
        let freeFrame = canvas.viewport(floating.rect)
        let grab = CGPoint(x: freeFrame.midX - 5, y: freeFrame.midY + 2)
        editor.canvasSelectionChanged([childID, branchID], primary: childID)
        canvas.mouseMoved(with: mouse(.mouseMoved, at: grab, in: canvas))
        try expect(editor.activeTopicIDs == [childID, branchID], "Hover preserves a multiple selection")
        editor.canvasSelected(childID)
        canvas.mouseMoved(with: mouse(.mouseMoved, at: grab, in: canvas))
        try expect(editor.activeTopicID == branchID, "Hover selects an existing free topic")
        canvas.mouseDown(with: mouse(.leftMouseDown, at: grab, in: canvas))
        let dragY: CGFloat = 3
        for dragX: CGFloat in [4, 9, 6] {
            let point = CGPoint(x: grab.x + dragX, y: grab.y + dragY)
            canvas.mouseDragged(with: mouse(.leftMouseDragged, at: point, in: canvas))
            for item in [floating, child] {
                let expected = item.rect.offsetBy(dx: dragX / canvas.zoom, dy: dragY / canvas.zoom)
                try expect(canvas.displayedTopicRect(for: item.id).map {
                    hypot($0.minX - expected.minX, $0.minY - expected.minY) < 0.01
                } == true, "Each drag event moves the full subtree, preserving the grab point")
            }
        }
        try expect(document.workbook.topic(branchID, in: 0)?["position"] as? [String: Double] == firstPosition,
                   "Pointer events only preview the move until release")
        let drop = CGPoint(x: grab.x + 6, y: grab.y + dragY)
        canvas.mouseUp(with: mouse(.leftMouseUp, at: drop, in: canvas))
        try expect(canvas.scene?.byID[branchID].map {
            hypot($0.rect.minX - floating.rect.minX - 6 / canvas.zoom,
                  $0.rect.minY - floating.rect.minY - dragY / canvas.zoom) < 0.01
        } == true, "Releasing inside the original topic commits the small move at the preview position")
        document.history.undo()
        try expect(document.workbook.topic(branchID, in: 0)?["position"] as? [String: Double] == firstPosition,
                   "One undo restores the floating subtree's position")
        settle()
        let secondBlank = CGPoint(x: detached.bounds.midX + 18, y: detached.bounds.maxY + 57)
        try drag(canvas, node: branchID, to: secondBlank)
        let secondPosition = document.workbook.topic(branchID, in: 0)?["position"] as? [String: Double]
        try expect(secondPosition != firstPosition, "Existing floating topic can be placed freely")

        settle()
        guard let anchorID = document.workbook.sheets[0].root.children().first?.id,
              let anchor = canvas.scene?.byID[anchorID] else { throw Failure("Reorder fixture lacks an anchor") }
        let gap = CGPoint(x: anchor.rect.midX, y: anchor.rect.minY - 7)
        try drag(canvas, node: branchID, to: gap) {
            try expect(editor.surface.status.stringValue.contains("插入到"), "The drop preview describes the gap")
            try capture(editor.surface, at: folder.appendingPathComponent("interaction-drag.png"))
        }
        try expect(document.workbook.sheets[0].root.children().first?.id == branchID,
                   "Dropping between topics magnetically reinserts as a sibling")

        settle()
        guard let scene = canvas.scene, let root = scene.byID[scene.rootID], scene.layout == .balanced else {
            throw Failure("Side-change fixture lacks its root")
        }
        let split = document.workbook.sheets[0].root.rightTopicCount
        let leftPort = CGPoint(x: root.rect.minX + root.rect.width / 5, y: root.rect.midY)
        try drag(canvas, node: branchID, to: leftPort)
        try expect(document.workbook.sheets[0].root.rightTopicCount == split - 1 &&
                   canvas.scene?.byID[branchID]?.direction == .left,
                   "Dropping on the other half of the root changes the branch side")
        document.history.undo()
        try expect(canvas.scene?.byID[branchID]?.direction == .right, "Undo restores real branch membership")
        document.history.redo()
        try expect(canvas.scene?.byID[branchID]?.direction == .left, "Redo reapplies the branch move")

        settle()
        guard let final = canvas.scene else { throw Failure("Double-click fixture missing") }
        let doublePoint = CGPoint(x: final.bounds.midX + 14, y: final.bounds.maxY + 58)
        let inView = fittedPoint(doublePoint, in: canvas)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: inView, in: canvas))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: inView, in: canvas))
        try expect(document.workbook.sheets[0].root.children("detached").isEmpty, "One blank click creates no topic")
        canvas.mouseDown(with: mouse(.leftMouseDown, at: inView, in: canvas, clicks: 2))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: inView, in: canvas, clicks: 2))
        let floatingID = editor.activeTopicID
        try expect(document.workbook.sheets[0].root.children("detached").first?.id == floatingID &&
                   inlineField(in: editor) == nil,
                   "Double-clicking blank space creates and selects a floating topic without editing")
        guard let window = editor.window,
              let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "q",
                                         charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12) else {
            throw Failure("Could not create keyboard event")
        }
        let priorZoom = canvas.zoom
        canvas.keyDown(with: key)
        editor.commitPending()
        try expect(document.workbook.topic(floatingID, in: 0)?.title == "q", "Typing on a selected node edits it directly")
        try expect(abs(canvas.zoom - priorZoom) < 0.001, "Inline edit keeps current zoom")
        return floatingID
    }

    private static func verifyMagneticDrops(at folder: URL) throws {
        guard let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? MindDocument,
              let editor = document.windowControllers.first as? EditorController else { throw Failure("No drag fixture window") }
        defer { document.close() }
        let canvas = editor.surface.canvas
        var root = document.workbook.sheets[0].root, free = newTopic("自由主题")
        let first = newTopic("分支一"), second = newTopic("分支二"), detail = newTopic("随附内容")
        free.setChildren([detail])
        free["position"] = ["x": -100, "y": 150]
        root.setRootBranches([first, second], rightCount: 2)
        root.setChildren([free], group: "detached")
        func send(_ kind: NSEvent.EventType, at point: CGPoint) {
            let location = canvas.viewport(CGRect(origin: point, size: .zero)).origin
            let event = mouse(kind, at: location, in: canvas)
            switch kind {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        func grab() throws {
            guard let rect = canvas.scene?.byID[free.id]?.rect else { throw Failure("Missing free topic") }
            send(.leftMouseDown, at: CGPoint(x: rect.midX, y: rect.midY))
        }
        for layout in MapLayout.allCases {
            root["structureClass"] = layout.rawValue
            document.change("吸附测试") { book in book.sheets[0]["rootTopic"] = root; return true }
            canvas.fit()
            RunLoop.main.run(until: Date().addingTimeInterval(0.20))
            guard let target = canvas.scene?.byID[first.id], let next = canvas.scene?.byID[second.id] else {
                throw Failure("Missing drop targets")
            }
            let rect = target.rect, unit = min(1.6, 1 / canvas.zoom)
            func atTip(_ distance: CGFloat) -> CGPoint {
                switch target.direction {
                case .right: return CGPoint(x: rect.maxX + distance * unit, y: rect.midY)
                case .left: return CGPoint(x: rect.minX - distance * unit, y: rect.midY)
                case .down: return CGPoint(x: rect.midX, y: rect.maxY + distance * unit)
                case .up: return CGPoint(x: rect.midX, y: rect.minY - distance * unit)
                }
            }
            if layout == .right, let source = canvas.scene?.byID[free.id], let window = editor.window {
                let grip = source.rect.width - 3
                let offCenter = CGPoint(x: rect.maxX + 6 * unit + grip, y: rect.midY)
                send(.leftMouseDown, at: CGPoint(x: source.rect.minX + grip, y: source.rect.midY))
                send(.leftMouseDragged, at: offCenter)
                try expect(grip > 52 * unit && canvas.visibleInsertion?.target == first.id,
                           "The leading edge can attach when a topic is grabbed at its far end")
                canvas.keyDown(with: key(.keyDown, "\u{1b}", code: 53, in: window))
                send(.leftMouseUp, at: offCenter)
                try expect(canvas.visibleInsertion == nil && document.workbook.sheets[0].root.children("detached").first?.id == free.id,
                           "Escape cancels the visible attachment before mouse-up")
            }
            try grab()
            send(.leftMouseDragged, at: atTip(39))
            try expect(canvas.visibleInsertion?.target == first.id && canvas.visibleInsertion?.placement == .inside &&
                       document.workbook.sheets[0].root.children("detached").first?.id == free.id,
                       "Approaching the branch tip previews a child without modifying the document")
            if layout == .right { try capture(canvas, at: folder.appendingPathComponent("branch-drop-preview.png")) }
            send(.leftMouseDragged, at: atTip(55))
            try expect(canvas.visibleInsertion?.target == first.id, "Small outward motion retains the displayed destination")
            send(.leftMouseDragged, at: atTip(165))
            try expect(canvas.visibleInsertion == nil, "Leaving the branch clears its insertion marker")
            send(.leftMouseDragged, at: atTip(38))
            send(.leftMouseUp, at: atTip(39))
            let attached = document.workbook.topic(first.id, in: 0)?.children().first
            try expect(attached?.id == free.id && attached?.children().first?.id == detail.id && attached?["position"] == nil,
                       "Releasing outside the target attaches the original subtree to the displayed parent")
            if layout == .right {
                let url = folder.appendingPathComponent("native-attached.xmind")
                try document.data(ofType: type).write(to: url)
                var reopened = Workbook()
                _ = try XMindFile(data: Data(contentsOf: url), workbook: &reopened)
                try expect(reopened.topic(first.id, in: 0)?.children().first?.id == free.id &&
                           reopened.sheets[0].root.children("detached").isEmpty,
                           "The attachment survives saving and reopening the XMind file")
            }
            document.history.undo()
            RunLoop.main.run(until: Date().addingTimeInterval(0.19))
            try expect(document.workbook.sheets[0].root.children("detached").first?.id == free.id,
                       "One undo returns the subtree to the floating group")

            let vertical = target.direction.isVertical
            let gap: CGPoint
            if vertical {
                gap = CGPoint(x: (rect.maxX + next.rect.minX) / 2,
                              y: target.direction == .up ? rect.maxY + 16 * unit : rect.minY - 16 * unit)
            } else {
                gap = CGPoint(x: target.direction == .left ? rect.maxX + 16 * unit : rect.minX - 16 * unit,
                              y: (rect.maxY + next.rect.minY) / 2)
            }
            try grab()
            send(.leftMouseDragged, at: gap)
            try expect(canvas.visibleInsertion != nil && canvas.visibleInsertion?.placement != .inside,
                       "The incoming connector gap previews a sibling in every layout")
            send(.leftMouseUp, at: gap)
            try expect(document.workbook.sheets[0].root.children().map(\.id) == [first.id, free.id, second.id],
                       "The displayed gap becomes the real sibling order")
        }
        print("PASS: Native branch-tip and sibling-gap drops in five layouts, hysteresis, leaving a target and undo")
    }

    private static func verifyRootFolding(at folder: URL) throws {
        let controller = NSDocumentController.shared
        guard let document = try controller.openUntitledDocumentAndDisplay(true) as? MindDocument,
              let editor = document.windowControllers.first as? EditorController, let window = editor.window else {
            throw Failure("Could not open the grouped folding fixture")
        }
        defer { document.close() }
        window.makeKeyAndOrderFront(nil)
        var root = document.workbook.sheets[0].root
        var branch = newTopic("分支主题 1")
        branch.setChildren([newTopic("下一级主题")])
        root.setRootBranches([branch, newTopic("分支主题 2"), newTopic("分支主题 3")], rightCount: 2)
        for layout in MapLayout.allCases {
            root["structureClass"] = layout.rawValue
            document.change("折叠验收样本") { workbook in
                workbook.sheets[0]["rootTopic"] = root
                return true
            }
            try verifyFoldControl(editor: editor, branchID: root.id, captureAt: layout == .balanced ? folder : nil)
        }
        let canvas = editor.surface.canvas
        root["structureClass"] = MapLayout.balanced.rawValue
        var overlay = newTopic("重叠的自由主题")
        guard let rootRect = canvas.scene?.byID[root.id]?.rect else { throw Failure("Missing root rect") }
        overlay["position"] = ["x": rootRect.maxX + 4, "y": rootRect.midY - 15]
        root.setChildren([overlay], group: "detached")
        document.change("外部主题覆盖折叠按钮") { workbook in
            workbook.sheets[0]["rootTopic"] = root
            return true
        }
        canvas.centerOnRoot()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard let scene = canvas.scene, let parent = scene.byID[root.id], let free = scene.byID[overlay.id],
              case .branch(let anchor) = scene.foldAnchors[root.id] else { throw Failure("Missing overlapping fold control") }
        let ends = anchor.endpoints(from: parent.rect, to: anchor.to.flatMap { scene.byID[$0]?.rect })
        let point = CGPoint(x: (ends.start.x + ends.end.x)/2, y: (ends.start.y + ends.end.y)/2)
        try expect(free.rect.contains(point), "The floating topic actually covers the collapse control")
        let screen = canvas.viewport(CGRect(origin: point, size: .zero)).origin
        canvas.mouseMoved(with: mouse(.mouseMoved, at: screen, in: canvas))
        try expect(canvas.visibleFoldCenter == point, "A partially covered fold control remains reachable on hover")
        func press(_ p: CGPoint, clicks: Int = 1) {
            canvas.mouseDown(with: mouse(.leftMouseDown, at: p, in: canvas, clicks: clicks))
            canvas.mouseUp(with: mouse(.leftMouseUp, at: p, in: canvas, clicks: clicks))
        }
        press(screen)
        press(screen, clicks: 2)
        guard let badge = canvas.foldedBadgeFrame(for: root.id) else { throw Failure("Covered button did not fold") }
        try expect(!canvas.isEditing && editor.activeTopicID == root.id && canvas.scene?.nodes.count == 2,
                   "A second press after collapse cannot create, rename or select the overlapping free topic")
        let badgePoint = CGPoint(x: badge.midX, y: badge.midY)
        try expect(free.rect.contains(badgePoint), "The floating topic also covers the expansion badge")
        press(canvas.viewport(CGRect(origin: badgePoint, size: .zero)).origin)
        try expect(canvas.scene?.nodes.count == scene.nodes.count && editor.activeTopicID == root.id, "The badge expands through the overlap")
        let freeRect = canvas.viewport(free.rect)
        let freePoint = CGPoint(x: freeRect.maxX - 9, y: freeRect.midY)
        canvas.mouseMoved(with: mouse(.mouseMoved, at: freePoint, in: canvas))
        try expect(editor.activeTopicID == overlay.id, "The rest of the floating topic remains selectable by hovering")
        press(freePoint)
        press(freePoint, clicks: 2)
        try expect(canvas.isEditing, "Double-clicking a floating title still opens the inline editor")
        let rootPoint = canvas.viewport(parent.rect)
        canvas.mouseMoved(with: mouse(.mouseMoved, at: CGPoint(x: rootPoint.midX, y: rootPoint.midY), in: canvas))
        try expect(canvas.isEditing && editor.activeTopicID == overlay.id, "Hover does not interrupt text editing")
        canvas.finishEditing(cancel: true)
    }

    private static func verifyInsertedAssets(at folder: URL) throws {
        let controller = NSDocumentController.shared
        guard let document = try controller.openUntitledDocumentAndDisplay(true) as? MindDocument,
              let editor = document.windowControllers.first as? EditorController, let window = editor.window else {
            throw Failure("Could not open the assets fixture")
        }
        defer { document.close() }
        window.makeKeyAndOrderFront(nil)
        let rootID = document.workbook.sheets[0].root.id
        let fixture = NSImage(size: CGSize(width: 420, height: 250), flipped: true) { rect in
            MapColors.tint[1].setFill()
            rect.fill()
            MapColors.root.setFill()
            NSBezierPath(roundedRect: CGRect(x: 96, y: 58, width: 228, height: 134), xRadius: 22, yRadius: 22).fill()
            return true
        }
        guard let tiff = fixture.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure("Could not generate the test image")
        }
        let sourceFolder = folder.appendingPathComponent("insert-source-" + mapID(), isDirectory: true)
        try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sourceFolder) }
        let imageURL = sourceFolder.appendingPathComponent("验证图片.png")
        let fileURL = sourceFolder.appendingPathComponent("验证 附件.txt")
        let content = Data("内嵌附件原始内容".utf8)
        try png.write(to: imageURL)
        try content.write(to: fileURL)
        editor.canvasImportFiles([imageURL, fileURL], topic: rootID, at: nil)
        let deadline = Date().addingTimeInterval(5)
        while document.workbook.embeddedAssets.count < 2 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let root = document.workbook.sheets[0].root
        guard let image = root.imagePath, let child = root.children().first, let attachment = child.attachmentPath,
              let visible = editor.surface.canvas.scene?.byID[rootID] else {
            throw Failure("Import did not place image and attachment on the map. \(editor.surface.status.stringValue)")
        }
        try expect(visible.image != nil && visible.imageSize.width > 200 && child.title == "验证 附件.txt",
                   "Inserted image has a readable preview and attachment displays its original name")
        try expect(editor.canvasMenu(for: child.id).items.contains { $0.title == "打开附件" },
                   "The attachment is actionable from the canvas")
        try FileManager.default.removeItem(at: imageURL)
        try FileManager.default.removeItem(at: fileURL)
        let file = try document.materializeAttachment(at: attachment)
        try expect(file.lastPathComponent == child.title && (try Data(contentsOf: file)) == content,
                   "The original name and bytes can be recovered without the source file")
        editor.surface.canvas.fit()
        RunLoop.main.run(until: Date().addingTimeInterval(0.19))
        try capture(editor.surface, at: folder.appendingPathComponent("assets-preview.png"))
        let archive = try document.data(ofType: type)
        try archive.write(to: folder.appendingPathComponent("图片与附件验收.xmind"))
        let zip = try ZipArchive(archive)
        let manifest = try zip.read("manifest.json", limit: 40_000)
        let manifestRecord = manifest.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? MapObject }
        let entries = manifestRecord?["file-entries"] as? MapObject
        try expect(entries?[image] != nil && entries?[attachment] != nil, "Modern manifest lists both assets")
        var reopened = Workbook()
        let container = try XMindFile(data: archive, workbook: &reopened)
        try expect(reopened.sheets[0].root.imagePath == image && container.imageData(at: image) == png &&
                   (try container.attachmentData(at: attachment)) == content, "Images and attachments round-trip without their originals")
        _ = reopened.remove(child.id, in: 0)
        let withoutAttachment = try ZipArchive(container.encode(reopened))
        try expect(!withoutAttachment.names.contains(attachment), "A removed embedded file is pruned on saving a reopened document")
        document.history.undo()
        try expect(document.workbook.embeddedAssets.isEmpty && document.workbook.sheets[0].root.imagePath == nil,
                   "One undo removes the entire import and its assets")
        document.history.redo()
        try expect(document.workbook.embeddedAssets.count == 2 && document.workbook.sheets[0].root.imagePath == image,
                   "Redo restores the image and attachment together")
        try verifyImageResizing(editor, document: document, rootID: rootID, at: folder)
        editor.canvasImportFiles([file], topic: nil, at: CGPoint(x: 280, y: 170))
        let floatingDeadline = Date().addingTimeInterval(5)
        while document.workbook.sheets[0].root.children("detached").isEmpty && Date() < floatingDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let floating = document.workbook.sheets[0].root.children("detached").first
        try expect(floating?.attachmentPath != nil && floating?["position"] != nil,
                   "Dropping an attachment on blank canvas creates a positioned floating topic")
        document.history.undo()

        let largeURL = sourceFolder.appendingPathComponent("较大的安装包.dmg")
        try content.write(to: largeURL)
        let handle = try FileHandle(forWritingTo: largeURL)
        let size = 340_000_000
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
        let large = try ImportedAsset.read(largeURL, as: .file)
        try FileManager.default.removeItem(at: largeURL)
        try expect(large.asset.data.count == size && large.asset.data.prefix(content.count) == content,
                   "An attachment the size of the reference installer keeps an independent file-backed copy")

        let old = try Data(contentsOf: folder.appendingPathComponent("legacy-original.xmind"))
        var legacy = Workbook()
        let original = try XMindFile(data: old, workbook: &legacy)
        let oldRootID = legacy.sheets[0].root.id
        let resizedImage = document.workbook.sheets[0].root["image"] as? MapObject
        legacy.embeddedAssets = document.workbook.embeddedAssets
        legacy.edit(oldRootID, in: 0) { $0["image"] = resizedImage }
        legacy.insert([child], after: oldRootID, in: 0, sibling: false)
        let updated = try original.encode(legacy)
        let updatedZip = try ZipArchive(updated)
        let legacyManifest = try updatedZip.read("META-INF/manifest.xml", limit: 40_000).flatMap { String(data: $0, encoding: .utf8) }
        var oldReopened = Workbook()
        let oldContainer = try XMindFile(data: updated, workbook: &oldReopened)
        let legacyImage = oldReopened.sheets[0].root["image"] as? MapObject
        try expect(oldContainer.isLegacy && oldReopened.sheets[0].root.imagePath == image &&
                   legacyImage?["width"] as? Double == resizedImage?["width"] as? Double &&
                   legacyImage?["height"] as? Double == resizedImage?["height"] as? Double &&
                   oldReopened.topic(child.id, in: 0)?.attachmentPath == attachment &&
                   legacyManifest?.contains(image) == true && legacyManifest?.contains(attachment) == true &&
                   oldContainer.imageData(at: image) == png && (try oldContainer.attachmentData(at: attachment)) == content,
                   "Legacy XMind keeps its XML format and both embedded files")
    }

    private static func verifyImageResizing(_ editor: EditorController, document: MindDocument, rootID: String,
                                            at folder: URL) throws {
        let canvas = editor.surface.canvas
        canvas.fit()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard let node = canvas.scene?.byID[rootID], let picture = node.imageRect else {
            throw Failure("Could not locate the fitted image")
        }
        try expect(node.rect.contains(picture) && picture.maxY + 6 < node.titleRect.minY,
                   "The image renders above the title within the topic")

        func visibleImage() throws -> CGRect {
            guard let frame = canvas.displayedImageFrame(for: rootID) else { throw Failure("The image should be visible") }
            return frame
        }
        func selectImage() throws {
            let frame = try visibleImage()
            let center = CGPoint(x: frame.midX, y: frame.midY)
            canvas.mouseDown(with: mouse(.leftMouseDown, at: center, in: canvas))
            canvas.mouseUp(with: mouse(.leftMouseUp, at: center, in: canvas))
            try expect(canvas.selectedImageID == rootID, "A click selects the image independently of its topic")
        }

        let initial = try visibleImage()
        let initialRecord = document.workbook.sheets[0].root["image"] as? MapObject
        try selectImage()
        let bottomRight = CGPoint(x: initial.maxX, y: initial.maxY)
        let outward = CGPoint(x: bottomRight.x + initial.width * 0.65, y: bottomRight.y + initial.height * 0.65)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: bottomRight, in: canvas))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: outward, in: canvas))
        let preview = try visibleImage()
        try expect(abs(preview.width / initial.width - 1.65) < 0.01 &&
                   abs(preview.height / initial.height - 1.65) < 0.01 &&
                   abs(preview.minX - initial.minX) < 1 && abs(preview.minY - initial.minY) < 1 &&
                   (document.workbook.sheets[0].root["image"] as? MapObject)?["width"] as? Double == initialRecord?["width"] as? Double,
                   "Dragging scales proportionally, anchors the opposite corner, and previews before saving")
        canvas.mouseUp(with: mouse(.leftMouseUp, at: outward, in: canvas))
        try expect(canvas.scene?.byID[rootID]?.imageSize.width ?? 0 > 400 && document.history.undoActionName == "调整图片大小" &&
                   abs((try visibleImage()).width - preview.width) < 0.5,
                   "Releasing a drag commits exactly the previewed size as one undo action")
        try capture(editor.surface, at: folder.appendingPathComponent("image-resizing-light.png"))

        let resized = document.workbook.sheets[0].root["image"] as? MapObject
        let archive = try document.data(ofType: type)
        var reopened = Workbook()
        let container = try XMindFile(data: archive, workbook: &reopened)
        let record = reopened.sheets[0].root["image"] as? MapObject
        let imagePath = node.topic.imagePath ?? ""
        try expect(record?["width"] as? Double == resized?["width"] as? Double &&
                   record?["height"] as? Double == resized?["height"] as? Double &&
                   container.imageData(at: imagePath) == document.workbook.embeddedAssets[imagePath]?.data,
                   "Saved XMind restores the resized dimensions and has the same original image bytes")

        canvas.zoomBy(0.65)
        let enlarged = try visibleImage()
        let topLeft = enlarged.origin
        let inward = CGPoint(x: topLeft.x + enlarged.width * 0.55, y: topLeft.y + enlarged.height * 0.55)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: topLeft, in: canvas))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: inward, in: canvas))
        let smaller = try visibleImage()
        try expect(abs(smaller.width / enlarged.width - 0.45) < 0.01 &&
                   abs(smaller.maxX - enlarged.maxX) < 1 && abs(smaller.maxY - enlarged.maxY) < 1,
                   "The other corner shrinks the image smoothly at a different canvas zoom")
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: canvas.window?.windowNumber ?? 0, context: nil,
                                            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                            isARepeat: false, keyCode: 53) else { throw Failure("Cannot send Escape") }
        canvas.keyDown(with: escape)
        canvas.mouseUp(with: mouse(.leftMouseUp, at: inward, in: canvas))
        try expect((try visibleImage()) == enlarged && canvas.selectedImageID == nil,
                   "Escape cancels a resize and restores the original viewport")
        try selectImage()
        canvas.mouseDown(with: mouse(.leftMouseDown, at: topLeft, in: canvas))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: inward, in: canvas))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: inward, in: canvas))
        try expect(abs((try visibleImage()).width - smaller.width) < 0.5,
                   "Releasing the upper-left handle commits the reduced size")
        document.history.undo()
        try expect((document.workbook.sheets[0].root["image"] as? MapObject)?["width"] as? Double == resized?["width"] as? Double,
                   "Undo restores the previous size")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        try selectImage()
        let boundsBefore = try visibleImage()
        let corner = CGPoint(x: boundsBefore.maxX, y: boundsBefore.maxY)
        let farIn = CGPoint(x: corner.x - boundsBefore.width * 3, y: corner.y - boundsBefore.height * 3)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: corner, in: canvas))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: farIn, in: canvas))
        let minimum = try visibleImage()
        try expect(abs(minimum.width / canvas.zoom - node.widthWithoutImage) < 0.5,
                   "Image shrinking stops at the topic's width without its image")
        canvas.keyDown(with: escape)
        canvas.mouseUp(with: mouse(.leftMouseUp, at: farIn, in: canvas))
        try selectImage()
        let farOut = CGPoint(x: corner.x + 6_000, y: corner.y + 6_000)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: corner, in: canvas))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: farOut, in: canvas))
        let maximum = try visibleImage()
        try expect(canvas.bounds.insetBy(dx: 12, dy: 12).contains(maximum) && maximum.width > boundsBefore.width,
                   "The largest image fits inside the actual canvas, even if the pointer crosses the window edge")
        canvas.keyDown(with: escape)
        canvas.mouseUp(with: mouse(.leftMouseUp, at: farOut, in: canvas))
        try selectImage()
        let oldAppearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .darkAqua)
        defer { NSApp.appearance = oldAppearance }
        try capture(editor.surface, at: folder.appendingPathComponent("image-resizing-dark.png"))

        editor.canvasPerformed(.delete)
        try expect(document.workbook.sheets[0].root.imagePath == nil &&
                   !document.workbook.sheets[0].root.children().isEmpty && canvas.selectedImageID == nil,
                   "Deletion while the image is selected removes only the picture")
        document.history.undo()
        try expect((document.workbook.sheets[0].root["image"] as? MapObject)?["width"] as? Double == resized?["width"] as? Double,
                   "Undo restores a removed image at its resized dimensions")
    }

    private static func verifyMCPTransaction() throws {
        guard let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(false) as? MindDocument else {
            throw Failure("Cannot open MCP fixture")
        }
        defer { document.close() }
        document.makeWindowControllers()
        guard let editor = document.windowControllers.first as? EditorController else { throw Failure("Cannot create MCP test editor") }
        let root = document.workbook.sheets[0].root
        var response: MapObject?
        let operations: [MapObject] = [
            ["op": "update_topic", "topicId": root.id, "title": "AI 编辑验收"],
            ["op": "add_topic", "title": "计划", "ref": "plan"],
            ["op": "add_topic", "title": "检查", "parentId": "$plan"]
        ]
        MCPDocuments.handle(["tool": "mozhi_edit_map", "arguments": ["documentId": document.mcpID, "operations": operations]]) { response = $0 }
        guard let result = response?["result"] as? MapObject, let refs = result["refs"] as? [String: String],
              let plan = refs["plan"] else { throw Failure("MCP batch failed: \(String(describing: response))") }
        try expect(editor.surface.canvas.scene?.byID[plan]?.topic.children().first?.title == "检查" &&
                   editor.surface.canvas.scene?.byID[root.id]?.topic.title == "AI 编辑验收",
                   "MCP edits the live AppKit canvas and resolves references between operations")
        try expect(document.history.undoActionName == "AI 批量编辑", "A successful batch creates one undo entry")
        guard let window = editor.window else { throw Failure("Cannot read MCP fixture window") }
        editor.surface.canvas.beginEditing(plan)
        guard let field = inlineField(in: editor) else { throw Failure("Cannot edit MCP fixture title") }
        let responder = window.firstResponder
        if let input = field.currentEditor() as? NSTextView { input.string = "手工输入中" }
        else { field.stringValue = "手工输入中" }
        let calls: [(MozhiMCPTool, MapObject)] = [(.edit, ["operations": operations]), (.focus, ["topicId": root.id]), (.save, [:])]
        for (tool, fields) in calls {
            let arguments = fields.merging(["documentId": document.mcpID]) { _, id in id }
            MCPDocuments.handle(["tool": tool.rawValue, "arguments": arguments]) { response = $0 }
            try expect((response?["error"] as? String)?.contains("正在手动编辑") == true && window.firstResponder === responder,
                       "MCP \(tool.rawValue) leaves the current field and first responder alone")
        }
        MCPDocuments.handle(["tool": MozhiMCPTool.preview.rawValue, "arguments": ["documentId": document.mcpID]]) { response = $0 }
        try expect(response?["image"] != nil && inlineField(in: editor) === field && window.firstResponder === responder &&
                   document.workbook.topic(plan, in: 0)?.title == "计划", "Preview renders during an uncommitted manual edit")
        editor.surface.canvas.finishEditing(cancel: true)
        document.history.undo()
        try expect(editor.surface.canvas.scene?.byID[plan] == nil && document.workbook.sheets[0].root.title == root.title,
                   "Undo restores the entire batch and updates the visible canvas")
    }

    private static func verifyFoldControl(editor: EditorController, branchID: String, captureAt folder: URL? = nil) throws {
        let canvas = editor.surface.canvas
        func settle() {
            canvas.fit()
            RunLoop.main.run(until: Date().addingTimeInterval(0.19))
        }
        func click(_ point: CGPoint) {
            let location = fittedPoint(point, in: canvas)
            canvas.mouseDown(with: mouse(.leftMouseDown, at: location, in: canvas))
            canvas.mouseUp(with: mouse(.leftMouseUp, at: location, in: canvas))
        }
        func midpoint(_ edge: MapScene.Edge, parent: MapScene.Node, in scene: MapScene) -> CGPoint {
            let ends = edge.endpoints(from: parent.rect, to: edge.to.flatMap { scene.byID[$0]?.rect })
            return CGPoint(x: (ends.start.x + ends.end.x) / 2, y: (ends.start.y + ends.end.y) / 2)
        }

        settle()
        guard let scene = canvas.scene, let parent = scene.byID[branchID],
              case .branch(let anchor) = scene.foldAnchors[branchID] else {
            throw Failure("The expanded topic lacks a fold anchor")
        }
        let children = parent.topic.children().map(\.id)
        let connectors = scene.edges.filter { $0.from == branchID }
        let sharedStem = children.count > 1 && !(scene.layout == .timeline && branchID == scene.rootID)
        try expect(!sharedStem || anchor.to == nil, "A group of sibling branches uses its shared stem as the anchor")

        let onTopic = fittedPoint(CGPoint(x: parent.rect.midX, y: parent.rect.midY), in: canvas)
        canvas.mouseMoved(with: mouse(.mouseMoved, at: onTopic, in: canvas))
        try expect(canvas.visibleFoldCenter == nil, "Hovering the topic itself leaves the fold control hidden")
        let center = midpoint(anchor, parent: parent, in: scene)
        for edge in connectors {
            let onLine = fittedPoint(midpoint(edge, parent: parent, in: scene), in: canvas)
            canvas.mouseMoved(with: mouse(.mouseMoved, at: onLine, in: canvas))
            guard let visible = canvas.visibleFoldCenter else { throw Failure("No control when hovering a branch connector") }
            try expect(hypot(visible.x - center.x, visible.y - center.y) < 0.1,
                       "Hovering different child connectors always reveals the same fold control")
        }

        if let folder { try capture(canvas, at: folder.appendingPathComponent("expanded-branches.png")) }
        let collapsePoint = fittedPoint(center, in: canvas)
        click(center)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: collapsePoint, in: canvas, clicks: 2))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: collapsePoint, in: canvas, clicks: 2))
        guard let folded = canvas.scene, let topic = folded.byID[branchID] else {
            throw Failure("The folded topic disappeared")
        }
        try expect(topic.folded && topic.childCount == children.count && children.allSatisfy { folded.byID[$0] == nil } &&
                   !folded.edges.contains(where: { $0.from == branchID }) && canvas.visibleFoldCenter == nil &&
                   editor.activeTopicID == branchID && Set(folded.byID.keys).isSubset(of: scene.byID.keys),
                   "One click hides every child connector, leaving the correct direct child count")
        settle()
        guard let badge = canvas.foldedBadgeFrame(for: branchID) else { throw Failure("No clickable count badge") }
        try expect(!badge.intersects(topic.rect), "The count badge is outside the collapsed topic")
        if let folder { try capture(canvas, at: folder.appendingPathComponent("collapsed-count.png")) }
        let expandPoint = fittedPoint(CGPoint(x: badge.midX, y: badge.midY), in: canvas)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: expandPoint, in: canvas))
        let jitter = CGPoint(x: expandPoint.x + 5, y: expandPoint.y)
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: jitter, in: canvas))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: jitter, in: canvas))
        canvas.mouseDown(with: mouse(.leftMouseDown, at: expandPoint, in: canvas, clicks: 2))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: expandPoint, in: canvas, clicks: 2))
        try expect(children.allSatisfy { canvas.scene?.byID[$0] != nil } && canvas.foldedBadgeFrame(for: branchID) == nil &&
                   canvas.scene?.nodes.count == scene.nodes.count && !canvas.isEditing && editor.activeTopicID == branchID,
                   "Clicking the count opens every child and removes the badge")
    }

    private static func verifyAIClipboard(in surface: EditorSurface, window: NSWindow, folder: URL) throws {
        guard let app = NSApp.delegate as? MozhiDelegate, let binary = Bundle.main.executableURL?.path else {
            throw Failure("The application or MCP executable could not be located")
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let originalAppearance = NSApp.appearance
        let originalSize = surface.bounds.size
        defer {
            NSApp.appearance = originalAppearance
            window.setContentSize(originalSize)
            surface.layoutSubtreeIfNeeded()
        }
        let menu = app.aiConnectionMenu(in: surface, pasteboard: board)
        let items = menu.items.filter { !$0.isSeparatorItem }
        try expect(surface.aiConnection.target === app &&
                   surface.aiConnection.action == #selector(MozhiDelegate.showAIConnectionMenu(_:)) &&
                   surface.aiConnection.imagePosition == .imageOnly && surface.aiConnection.image?.isTemplate == true &&
                   NSApp.mainMenu?.items.contains(where: { $0.submenu?.title == "AI 连接" }) == false &&
                   items.map(\.title) == ["允许本地 AI 控制", "复制 MCP 配置（JSON）", "复制 Codex 添加命令"] &&
                   items.first?.state == (MCPDocuments.enabled ? .on : .off),
                   "The AI connection icon opens the clipboard actions from the toolbar")

        func copy(_ item: NSMenuItem, expecting message: String) throws -> String {
            guard let action = item.action, NSApp.sendAction(action, to: item.target, from: item),
                  let text = board.string(forType: .string), let status = surface.activeClipboardFeedback else {
                throw Failure("The copy action did not deliver text and feedback")
            }
            try expect(status.message == message && surface.bounds.contains(status.frame) && status.frame.minY > surface.aiConnection.frame.maxY,
                       "Copy confirmation is visible below the toolbar and inside the current window")
            return text
        }

        NSApp.appearance = NSAppearance(named: .aqua)
        let config = try copy(items[1], expecting: "已复制 MCP 配置")
        let root = try JSONSerialization.jsonObject(with: Data(config.utf8)) as? MapObject
        let servers = root?["mcpServers"] as? [String: MapObject]
        try expect(servers?["mozhi"]?["command"] as? String == binary && servers?["mozhi"]?["args"] as? [String] == ["--mcp"],
                   "The copied JSON points to this application’s MCP executable")
        try capture(surface, at: folder.appendingPathComponent("mcp-copy-light.png"))

        NSApp.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(CGSize(width: 810, height: 480))
        surface.layoutSubtreeIfNeeded()
        let command = try copy(items[2], expecting: "已复制 Codex 添加命令")
        let quoted = "'" + binary.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try expect(command == "codex mcp add mozhi -- \(quoted) --mcp", "The Codex action copies the shell command with a quoted path")
        try capture(surface, at: folder.appendingPathComponent("codex-copy-dark.png"))
        RunLoop.main.run(until: Date().addingTimeInterval(2.55))
        try expect(surface.activeClipboardFeedback == nil, "The confirmation dismisses automatically")
    }

    private static func verifyAutosaveAndExport(document: MindDocument, editor: EditorController, file: URL,
                                                topicID: String, folder: URL) throws {
        func waitForAutosave() {
            let deadline = Date().addingTimeInterval(9)
            while document.hasUnautosavedChanges && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.20))
            }
        }
        let shareMenu = editor.shareMenu()
        guard let save = shareMenu.items.first, let saveAction = save.action else { throw Failure("The share menu lacks Save") }
        try expect(save.title == "保存" && save.keyEquivalent == "s" && shareMenu.items.count == 6,
                   "The share menu offers Save first and keeps all four export formats")
        let manualTitle = "从分享菜单保存"
        editor.canvasRename(topicID, to: manualTitle)
        try expect(NSApp.sendAction(saveAction, to: save.target, from: save), "Save in the share menu invokes the native document action")
        let saveDeadline = Date().addingTimeInterval(2)
        while document.isDocumentEdited && Date() < saveDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        var saved = Workbook()
        _ = try XMindFile(data: Data(contentsOf: file), workbook: &saved)
        try expect(!document.isDocumentEdited && saved.topic(topicID, in: 0)?.title == manualTitle,
                   "Saving from the share menu immediately persists a named document")
        let changedTitle = "自动保存内容"
        editor.canvasRename(topicID, to: changedTitle)
        waitForAutosave()
        _ = try XMindFile(data: Data(contentsOf: file), workbook: &saved)
        try expect(saved.topic(topicID, in: 0)?.title == changedTitle, "A named document persists edits without a manual save")

        let copyURL = folder.appendingPathComponent("自动保存副本.xmind")
        var completed = false
        var exportError: Error?
        document.exportCopy(to: copyURL) { error in
            exportError = error
            completed = true
        }
        let exportDeadline = Date().addingTimeInterval(4)
        while !completed && Date() < exportDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if let exportError { throw exportError }
        try expect(completed && document.fileURL == file, "Export keeps the named document at its current path")
        var exported = Workbook()
        _ = try XMindFile(data: Data(contentsOf: copyURL), workbook: &exported)
        try expect(exported.sheets.map(\.title) == document.workbook.sheets.map(\.title) &&
                   exported.topic(topicID, in: 0)?.title == changedTitle,
                   "The XMind copy preserves every canvas and the latest editor data")
        var refusedOriginal = false
        document.exportCopy(to: file) { refusedOriginal = $0 != nil }
        try expect(refusedOriginal, "Export does not overwrite the original open document")

        func rename(_ name: String) throws -> Error? {
            var completed = false
            var result: Error?
            document.renameFile(to: name) { result = $0; completed = true }
            let deadline = Date().addingTimeInterval(4)
            while !completed && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            try expect(completed, "File renaming completed for \(name)")
            return result
        }
        let conflict = try rename(copyURL.deletingPathExtension().lastPathComponent)
        try expect(conflict != nil && document.fileURL == file, "Renaming preserves a file that already has the requested name")
        let newName = "改名后自动保存-" + UUID().uuidString.prefix(8)
        if let error = try rename(String(newName)) { throw error }
        let renamed = folder.appendingPathComponent(newName + ".xmind")
        try expect(document.fileURL?.path == renamed.path && !FileManager.default.fileExists(atPath: file.path),
                   "Renaming moves the existing file and updates the document URL")
        editor.canvasRename(topicID, to: "改名后继续编辑")
        waitForAutosave()
        _ = try XMindFile(data: Data(contentsOf: renamed), workbook: &saved)
        try expect(saved.topic(topicID, in: 0)?.title == "改名后继续编辑" &&
                   !FileManager.default.fileExists(atPath: file.path),
                   "Subsequent autosaves write to the renamed file")
    }

    private static func verifyAnnotations(editor: EditorController, document: MindDocument, branchID: String,
                                          folder: URL) throws -> String {
        let canvas = editor.surface.canvas
        let nodes = document.workbook.topic(branchID, in: 0)?.children().prefix(2).map(\.id) ?? []
        guard nodes.count == 2 else { throw Failure("Annotation fixture lacks sibling topics") }
        func settle() {
            canvas.fit()
            RunLoop.main.run(until: Date().addingTimeInterval(0.19))
        }
        func selectSiblings(fromBoundary: Bool = false, sendDragEvent: Bool = true) throws {
            settle()
            guard let a = canvas.scene?.byID[nodes[0]], let b = canvas.scene?.byID[nodes[1]] else {
                throw Failure("Annotation fixture nodes aren't visible")
            }
            let area = a.rect.union(b.rect)
            let expandedStart = CGPoint(x: area.minX - 19, y: area.minY - 12)
            let actualStart = fromBoundary ? CGPoint(x: area.minX - 13, y: area.minY - 9) : expandedStart
            let first = fittedPoint(actualStart, in: canvas)
            let last = fittedPoint(CGPoint(x: area.maxX + 3, y: area.maxY + 3), in: canvas)
            try expect(canvas.bounds.contains(first) && canvas.bounds.contains(last), "Selection fixture uses visible canvas")
            canvas.mouseDown(with: mouse(.leftMouseDown, at: first, in: canvas))
            if sendDragEvent { canvas.mouseDragged(with: mouse(.leftMouseDragged, at: last, in: canvas)) }
            canvas.mouseUp(with: mouse(.leftMouseUp, at: last, in: canvas))
            try expect(editor.activeTopicIDs == Set(nodes), "Marquee selects the two visible siblings")
        }

        editor.canvasSelected(nodes[0])
        editor.surface.relation.performClick(nil)
        try expect(canvas.isLinking && canvas.relationStart == nodes[0], "Relationship tool activates from one selected topic")
        try selectSiblings(sendDragEvent: false)
        try expect(!canvas.isLinking, "A blank-space drag takes over the selection even with link mode active")
        if let second = canvas.scene?.byID[nodes[1]] {
            let point = fittedPoint(CGPoint(x: second.rect.midX, y: second.rect.midY), in: canvas)
            canvas.mouseDown(with: mouse(.leftMouseDown, at: point, in: canvas, modifiers: [.command]))
            canvas.mouseUp(with: mouse(.leftMouseUp, at: point, in: canvas, modifiers: [.command]))
            try expect(editor.activeTopicIDs == [nodes[0]], "Command-click toggles a selected topic")
            canvas.mouseDown(with: mouse(.leftMouseDown, at: point, in: canvas, modifiers: [.shift]))
            canvas.mouseUp(with: mouse(.leftMouseUp, at: point, in: canvas, modifiers: [.shift]))
            try expect(editor.activeTopicIDs == Set(nodes), "Shift-click adds a topic")
        }
        editor.surface.summary.performClick(nil)
        let summary = document.workbook.topic(branchID, in: 0)?.children("summary").first
        try expect(summary?.title == "概要" && editor.activeTopicID == summary?.id &&
                   inlineField(in: editor) == nil && canvas.scene?.summaryBrackets.count == 1,
                   "Summary command attaches a bracket and selects its editable topic")

        try selectSiblings()
        editor.surface.boundary.performClick(nil)
        guard let boundary = canvas.scene?.boundaries.first, let field = inlineField(in: editor),
              let window = editor.window, let input = field.currentEditor() as? NSTextView else {
            throw Failure("The new boundary should open a focused inline name field")
        }
        try expect(canvas.scene?.boundaries.count == 1 && editor.activeTopicIDs.isEmpty &&
                   canvas.selectedAnnotation == boundary.selection && window.attachedSheet == nil,
                   "Adding a boundary encloses the sibling range and uses the canvas editor")
        let emptyWidth = field.frame.width, leading = field.frame.minX
        input.insertText("逐字输入时外框标题同步伸展", replacementRange: input.selectedRange())
        let expandedWidth = field.frame.width
        try expect(!field.isBezeled && !field.drawsBackground && expandedWidth > emptyWidth + 50 &&
                   abs(field.frame.minX - leading) < 1 && window.firstResponder === input && canvas.scene?.boundaries.first?.title == "",
                   "Typing grows the attached boundary label while keeping the caret and document draft")
        input.insertText("  上新分组  ", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        try expect(field.frame.width < expandedWidth, "Replacing boundary text with a shorter name shrinks it before Return")
        try expect(canvas.control(field, textView: input, doCommandBy: NSSelectorFromString("insertNewline:")),
                   "Return commits the name field")
        try expect(inlineField(in: editor) == nil && canvas.scene?.boundaries.first?.title == "上新分组",
                   "The committed name appears above the boundary")
        document.history.undo()
        try expect(canvas.scene?.boundaries.first?.title.isEmpty == true, "Undo clears the new name")
        document.history.redo()
        try expect(canvas.scene?.boundaries.first?.title == "上新分组", "Redo restores the name")

        settle()
        let caption = fittedPoint(CGPoint(x: boundary.titleRect.minX + 6, y: boundary.titleRect.midY), in: canvas)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: caption, in: canvas, clicks: 2))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: caption, in: canvas, clicks: 2))
        guard let reopenedField = inlineField(in: editor), let reopenedInput = reopenedField.currentEditor() as? NSTextView else {
            throw Failure("Double-clicking a boundary name should edit it in place")
        }
        try expect(reopenedInput.string == "上新分组", "The existing name is available when editing")
        reopenedInput.string = "取消这次修改"
        try expect(canvas.control(reopenedField, textView: reopenedInput, doCommandBy: NSSelectorFromString("cancelOperation:")),
                   "Escape exits the name field")
        try expect(inlineField(in: editor) == nil && canvas.scene?.boundaries.first?.title == "上新分组",
                   "Cancel preserves the prior boundary name")

        try selectSiblings(fromBoundary: true)
        try expect(canvas.selectedAnnotation == nil, "Dragging from an unselected boundary starts marquee selection")
        editor.canvasSelectionChanged([], primary: nil)
        editor.surface.relation.performClick(nil)
        try expect(canvas.isLinking && canvas.relationStart == nil, "Relationship tool activates before selecting a source")
        guard let source = canvas.scene?.byID[nodes[0]], let target = canvas.scene?.byID[nodes[1]] else {
            throw Failure("Relationship gesture topics are missing")
        }
        let start = fittedPoint(CGPoint(x: source.rect.midX, y: source.rect.midY), in: canvas)
        let end = fittedPoint(CGPoint(x: target.rect.midX, y: target.rect.midY), in: canvas)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: start, in: canvas))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: end, in: canvas))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: end, in: canvas))
        try expect(!canvas.isLinking, "Link draft commits on drag release")
        guard let record = document.workbook.sheets[0].relationships.first(where: {
            Set([$0["end1Id"] as? String ?? "", $0["end2Id"] as? String ?? ""]) == Set(nodes)
        }) else { throw Failure("Relationship command did not link the selection") }
        let id = record.id
        try expect(canvas.selectedAnnotation == .relationship(id), "New relationship exposes its editing handles")
        func curve() throws -> RelationshipCurve {
            guard let scene = canvas.scene,
                  let record = scene.relationships.first(where: { $0.id == id }),
                  let from = scene.byID[record["end1Id"] as? String ?? ""],
                  let to = scene.byID[record["end2Id"] as? String ?? ""] else {
                throw Failure("Relationship endpoints have disappeared")
            }
            return RelationshipCurve(record: record, from: from, to: to)
        }
        func dragHandle(at current: CGPoint, offset: CGPoint) {
            let start = fittedPoint(current, in: canvas)
            let end = fittedPoint(CGPoint(x: current.x + offset.x, y: current.y + offset.y), in: canvas)
            canvas.mouseDown(with: mouse(.leftMouseDown, at: start, in: canvas))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, at: end, in: canvas))
            canvas.mouseUp(with: mouse(.leftMouseUp, at: end, in: canvas))
        }
        settle()
        let initial = try curve()
        dragHandle(at: initial.first, offset: CGPoint(x: 22, y: -29))
        let firstMoved = try curve()
        try expect(abs(firstMoved.first.x - initial.first.x - 22) < 2 &&
                   abs(firstMoved.first.y - initial.first.y + 29) < 2 && firstMoved.second == initial.second,
                   "First control handle moves independently")
        settle()
        dragHandle(at: firstMoved.second, offset: CGPoint(x: 34, y: 20))
        let bothMoved = try curve()
        try expect(abs(bothMoved.second.x - initial.second.x - 34) < 2 && bothMoved.first == firstMoved.first,
                   "Second control handle moves independently")
        document.history.undo()
        let undone = try curve()
        try expect(undone.controls == firstMoved.controls, "Relationship shape changes are undoable")
        document.history.redo()
        let redone = try curve()
        try expect(redone.controls == bothMoved.controls, "Relationship shape changes can be redone")
        settle()
        let middle = fittedPoint(redone.point(at: 0.5), in: canvas)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: middle, in: canvas, clicks: 2))
        canvas.mouseUp(with: mouse(.leftMouseUp, at: middle, in: canvas, clicks: 2))
        guard let relationField = inlineField(in: editor), let relationInput = relationField.currentEditor() as? NSTextView else {
            throw Failure("Double-clicking the relationship did not enter inline editing")
        }
        let midpoint = relationField.frame.midX, nameWidth = relationField.frame.width
        relationInput.insertText("直接在关联线中间输入名称", replacementRange: relationInput.selectedRange())
        try expect(window.attachedSheet == nil && relationField.frame.width > nameWidth + 50 &&
                   abs(relationField.frame.midX - midpoint) < 1 &&
                   document.workbook.sheets[0].relationships.first { $0.id == id }?.title == "",
                   "The relationship label grows around its center during inline editing")
        _ = canvas.control(relationField, textView: relationInput, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        try expect(inlineField(in: editor) == nil && canvas.scene?.relationships.first { $0.id == id }?.title == "",
                   "Escape discards the relationship draft")
        canvas.keyDown(with: key(.keyDown, "\r", code: 36, in: window))
        guard let confirmedField = inlineField(in: editor), let confirmedInput = confirmedField.currentEditor() as? NSTextView else {
            throw Failure("Return did not reopen the relationship label editor")
        }
        confirmedInput.insertText("依赖关系", replacementRange: confirmedInput.selectedRange())
        _ = canvas.control(confirmedField, textView: confirmedInput, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try expect(canvas.scene?.relationships.first { $0.id == id }?.title == "依赖关系" && inlineField(in: editor) == nil,
                   "Return commits the relationship name in place")
        try expect(try curve().controls == redone.controls, "Renaming preserves the curve geometry")
        try capture(editor.surface, at: folder.appendingPathComponent("annotations-preview.png"))
        return id
    }

    private static func inlineField(in editor: EditorController) -> NSTextField? {
        func find(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField { return field }
            return view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        return find(in: editor.surface.canvas)
    }

    private static func verifyInlineSheetName(_ editor: EditorController, document: MindDocument, in window: NSWindow) throws {
        let surface = editor.surface
        let original = document.workbook.sheets[0].title
        editor.renameSheet()
        let field = surface.tabNameField
        guard !field.isHidden, let input = field.currentEditor() as? NSTextView else {
            throw Failure("The footer did not open an inline canvas name field")
        }
        input.insertText("临时画布标题", replacementRange: input.selectedRange())
        _ = editor.control(field, textView: input, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        try expect(window.attachedSheet == nil && field.isHidden && document.workbook.sheets[0].title == original,
                   "Escape exits footer editing and preserves the canvas name")
        editor.renameSheet()
        guard let next = field.currentEditor() as? NSTextView else { throw Failure("Cannot reopen the footer field") }
        next.insertText("画布改名验收", replacementRange: next.selectedRange())
        _ = editor.control(field, textView: next, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try expect(window.attachedSheet == nil && field.isHidden && document.workbook.sheets[0].title == "画布改名验收" &&
                   editor.sheetIndex == 0, "Return renames the canvas in its footer tab")
        document.history.undo()
    }

    private static func verifyLiveTopicSizing(_ editor: EditorController, document: MindDocument, in window: NSWindow) throws {
        let canvas = editor.surface.canvas
        canvas.fit()
        let root = document.workbook.sheets[0].root
        guard let childID = root.children().first?.id, let scene = canvas.scene,
              let original = scene.byID[root.id], let child = scene.byID[childID] else {
            throw Failure("The live sizing fixture lacks a root or branch")
        }
        canvas.beginEditing(root.id)
        guard let field = inlineField(in: editor), let input = field.currentEditor() as? NSTextView else {
            throw Failure("The root did not receive an inline field editor")
        }
        let initialWidth = field.convert(field.bounds, to: canvas).width
        let marked = "womenzhengzaiceshi"
        let unspecified = NSRange(location: NSNotFound, length: 0)
        input.setMarkedText("wo", selectedRange: NSRange(location: 2, length: 0), replacementRange: input.selectedRange())
        input.setMarkedText(marked, selectedRange: NSRange(location: marked.utf16.count, length: 0),
                            replacementRange: unspecified)
        try expect(input.hasMarkedText() && input.string == marked && window.firstResponder === input &&
                   field.convert(field.bounds, to: canvas).width > initialWidth &&
                   canvas.scene?.byID[childID]?.rect != child.rect && document.workbook.sheets[0].root.title == root.title,
                   "A Pinyin composition resizes the root and branch before a candidate is accepted")
        let title = "青墨同学的一次答疑现场"
        input.insertText(title, replacementRange: input.markedRange())
        guard let wide = canvas.scene?.byID[root.id], let moved = canvas.scene?.byID[childID] else {
            throw Failure("The draft removed the root or branch")
        }
        try expect(!input.hasMarkedText() && wide.rect.width > original.rect.width && moved.rect != child.rect &&
                   field.convert(field.bounds, to: canvas).width > initialWidth,
                   "Typing grows the root, editor, and connected layout before confirmation")
        try expect(document.workbook.sheets[0].root.title == root.title && window.firstResponder === input,
                   "Live layout preserves the draft and native field editor")
        let lineBreak = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "\r",
                                         charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        input.keyDown(with: lineBreak)
        input.insertText("第二段", replacementRange: input.selectedRange())
        try expect(canvas.isEditing && input.string == title + "\n第二段" &&
                   (canvas.scene?.byID[root.id]?.titleHeight ?? 0) > wide.titleHeight,
                   "Shift-Return inserts a paragraph and expands the topic before confirmation")
        input.insertText("短标题", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        try expect(field.convert(field.bounds, to: canvas).width < wide.titleRect.width * canvas.zoom &&
                   canvas.scene?.byID[root.id]?.rect == original.rect,
                   "Replacing a draft with shorter text contracts the topic immediately")
        _ = canvas.control(field, textView: input, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        try expect(canvas.scene?.byID[root.id]?.rect == original.rect && document.workbook.sheets[0].root.title == root.title,
                   "Escape restores the committed title and geometry")

        canvas.beginEditing(root.id)
        guard let nextField = inlineField(in: editor), let next = nextField.currentEditor() as? NSTextView else {
            throw Failure("The inline field did not reopen")
        }
        next.insertText(title, replacementRange: NSRange(location: 0, length: next.string.utf16.count))
        let previewRect = canvas.scene?.byID[root.id]?.rect
        _ = canvas.control(nextField, textView: next, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try expect(document.workbook.sheets[0].root.title == title && canvas.scene?.byID[root.id]?.rect == previewRect,
                   "The confirmed title uses exactly the preview geometry")
        document.history.undo()
        try expect(document.workbook.sheets[0].root.title == root.title, "Undo reverts the title in one step")
        RunLoop.main.run(until: Date().addingTimeInterval(0.18))
        try verifyVisibleInputLines(editor, topicID: root.id, in: window)
        try verifyWrappedTopicTitles(editor, document: document)
    }

    private static func verifySingleLineComposition(_ editor: EditorController, topicID: String, in window: NSWindow) throws {
        let canvas = editor.surface.canvas
        let wasVisible = window.isVisible
        if !wasVisible { window.orderBack(nil) }
        defer { if !wasVisible { window.orderOut(nil) } }
        canvas.zoomBy(1.1 / canvas.zoom)
        canvas.beginEditing(topicID)
        defer { canvas.finishEditing(cancel: true) }
        guard let field = inlineField(in: editor), let input = field.currentEditor() as? NSTextView else {
            throw Failure("Missing single-line topic editor")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mozhi-ime-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }

        func paintedRowsOfFirstCharacter() throws -> Int {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            // cacheDisplay redraws missing glyphs. Read the window as it was actually presented.
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
            try capture.run()
            capture.waitUntilExit()
            guard capture.terminationStatus == 0,
                  let image = NSBitmapImageRep(data: try Data(contentsOf: file))?.cgImage else {
                throw Failure("Could not capture the topic editing window")
            }
            let glyph = input.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
            let scale = CGFloat(image.width) / window.frame.width
            let box = CGRect(x: (glyph.minX - window.frame.minX) * scale, y: (window.frame.maxY - glyph.maxY) * scale,
                             width: glyph.width * scale, height: glyph.height * scale).integral
            guard !box.isEmpty, let crop = image.cropping(to: box) else { throw Failure("Missing first glyph on screen") }
            let bitmap = NSBitmapImageRep(cgImage: crop)
            return (0..<bitmap.pixelsHigh).filter { y in
                (0..<bitmap.pixelsWide).contains { x in
                    (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.75
                }
            }.count
        }

        input.insertText("原生", replacementRange: input.selectedRange())
        let full = try paintedRowsOfFirstCharacter()
        try expect(full >= 14, "The reference character has visible strokes")
        input.insertText("文字很多的", replacementRange: input.selectedRange())
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let unspecified = NSRange(location: NSNotFound, length: 0)
        for spelling in ["u", "ui'hz", "ui"] {
            input.setMarkedText(spelling, selectedRange: NSRange(location: spelling.utf16.count, length: 0),
                                replacementRange: unspecified)
            let painted = try paintedRowsOfFirstCharacter()
            try expect(input.hasMarkedText() && abs(painted - full) <= 2,
                       "The first character keeps every stroke while composing \(spelling): \(painted)/\(full) rows")
        }
        input.insertText("时候", replacementRange: input.markedRange())
        let committed = try paintedRowsOfFirstCharacter()
        try expect(input.string == "原生文字很多的时候" && abs(committed - full) <= 2,
                   "Accepting the IME candidate preserves the whole single-line title")
    }

    private static func verifyVisibleInputLines(_ editor: EditorController, topicID: String, in window: NSWindow) throws {
        let canvas = editor.surface.canvas
        canvas.zoomBy(1.1 / canvas.zoom)
        canvas.beginEditing(topicID)
        guard let field = inlineField(in: editor), let input = field.currentEditor() as? NSTextView else {
            throw Failure("Missing active topic editor for visible-line check")
        }
        defer { canvas.finishEditing(cancel: true) }

        func checkEnds() throws {
            // Ask the native input client for screen rectangles. Accessing layoutManager here
            // would switch a TextKit 2 editor into compatibility mode and mask clipping.
            let visible = field.convert(field.visibleRect, to: nil)
                .intersection(input.convert(input.visibleRect, to: nil))
                .intersection(canvas.convert(canvas.bounds, to: nil))
            let onScreen = window.convertToScreen(visible).insetBy(dx: -1, dy: -1)
            let length = input.string.utf16.count
            for offset in [0, length - 1] {
                let glyph = input.firstRect(forCharacterRange: NSRange(location: offset, length: 1), actualRange: nil)
                try expect(!glyph.isEmpty && onScreen.contains(glyph),
                           "Clipped character \(offset) of \(length) while editing: glyph \(glyph), available \(onScreen)")
            }
        }

        let phrase = "输入文字非常长的时候会怎么样呢"
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString(phrase, forType: .string)
        for step in 1...13 {
            if step.isMultiple(of: 2) {
                try expect(input.readSelection(from: board, type: .string), "Native paste into the topic")
            } else {
                for character in phrase {
                    input.insertText(String(character), replacementRange: input.selectedRange())
                    try checkEnds()
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            try checkEnds()
        }
        try expect(input.string == String(repeating: phrase, count: 13), "Keep every typed and pasted character")
        input.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0),
                            replacementRange: input.selectedRange())
        try expect(input.hasMarkedText(), "Keep the active IME composition")
        try checkEnds()
        input.insertText("中文", replacementRange: input.markedRange())
        try checkEnds()
        input.insertText("短标题", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        try checkEnds()
    }

    private static func verifyWrappedTopicTitles(_ editor: EditorController, document: MindDocument) throws {
        let canvas = editor.surface.canvas
        let root = document.workbook.sheets[0].root
        guard let branch = root.children().first, let leaf = branch.children().first else {
            throw Failure("Missing branch or leaf for multiline editing")
        }
        let chinese = String(repeating: "如果文字写得很长，主题应该跟着折行。", count: 4)
        let mixed = "上新计划\n" + String(repeating: "NewProduct👨‍👩‍👧‍👦", count: 40) + "\n最后一行"
        let pasted = String(repeating: "完整保存长段落。", count: 1020) + "末尾验收"
        for (topic, text, zoom) in [(root, chinese, 1.0), (branch, mixed, 1.75), (leaf, pasted, 0.55)] {
            canvas.zoomBy(zoom / canvas.zoom)
            canvas.beginEditing(topic.id)
            guard let field = inlineField(in: editor), let input = field.currentEditor() as? NSTextView else {
                throw Failure("Could not edit a multiline topic")
            }
            input.insertText(text, replacementRange: input.selectedRange())
            guard let draft = canvas.scene?.byID[topic.id], let container = input.textContainer,
                  let manager = input.layoutManager else { throw Failure("Missing multiline preview") }
            manager.ensureLayout(for: container)
            let glyphs = manager.glyphRange(for: container)
            let lastGlyph = manager.glyphIndexForCharacter(at: text.utf16.count - 1)
            let finalLine = manager.lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            try expect(draft.displayText.string == text && draft.titleHeight > 64 &&
                       draft.rect.contains(draft.titleRect) && abs(container.size.width - draft.titleRect.width) < 0.01 &&
                       NSLocationInRange(lastGlyph, glyphs) && finalLine.maxY <= field.bounds.height + 1 &&
                       abs(finalLine.maxY - draft.titleHeight) <= finalLine.height + 1,
                       "Every line including the last glyph fits while typing and pasting at depth \(draft.depth): " +
                       "native \(finalLine.maxY), field \(field.bounds), title \(draft.titleRect)")
            if field.convert(field.bounds, to: canvas).height > canvas.bounds.height {
                let lastInCanvas = canvas.convert(finalLine.offsetBy(dx: input.textContainerOrigin.x,
                                                                    dy: input.textContainerOrigin.y), from: input)
                try expect(canvas.bounds.contains(CGPoint(x: lastInCanvas.midX, y: lastInCanvas.midY)),
                           "The insertion point stays on screen at the end of a tall topic")
                input.setSelectedRange(NSRange(location: 0, length: 0))
                let firstLine = manager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
                let beginning = input.convert(CGPoint(x: firstLine.midX + input.textContainerOrigin.x,
                                                      y: firstLine.midY + input.textContainerOrigin.y), to: canvas)
                try expect(canvas.bounds.contains(beginning), "Moving the caret to the first line scrolls the tall topic back")
            }
            _ = canvas.control(field, textView: input, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            try expect(document.workbook.topic(topic.id, in: 0)?.title == text &&
                       canvas.documentScene?.byID[topic.id]?.rect == draft.rect &&
                       canvas.documentScene?.byID[topic.id]?.displayText.string == text,
                       "Committing a wrapped title keeps the draft layout and complete text")
            var reopened = Workbook()
            _ = try XMindFile(data: document.data(ofType: type), workbook: &reopened)
            try expect(reopened.topic(topic.id, in: 0)?.title == text, "All title characters survive an XMind round trip")
            if topic.id == branch.id {
                let pdf = try canvas.export("pdf")
                let drawn = PDFDocument(data: pdf)?.string?.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace } ?? ""
                try expect(drawn.contains("最后一行"), "The native renderer draws the last line of the wrapped title")
            }
            document.history.undo()
            try expect(document.workbook.topic(topic.id, in: 0)?.title == topic.title, "One undo restores a long edit")
        }
        canvas.fit()
    }

    private static func verifyWheelPanning(in canvas: MapCanvas) throws {
        guard let scene = canvas.scene, let root = scene.byID[scene.rootID] else { throw Failure("Missing scroll target") }
        defer { canvas.centerOnRoot() }
        func check(_ unit: CGScrollEventUnit, x: Int32 = 0, y: Int32, points: CGFloat,
                   phase: CGScrollPhase? = nil, momentum: CGMomentumScrollPhase? = nil) throws {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 2,
                                   wheel1: y, wheel2: x, wheel3: 0) else { throw Failure("Missing scroll event") }
            if let phase { cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
            if let momentum { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue)) }
            guard let event = NSEvent(cgEvent: cg) else { throw Failure("Missing native wheel event") }
            let before = canvas.viewport(root.rect), zoom = canvas.zoom
            canvas.scrollWheel(with: event)
            let after = canvas.viewport(root.rect)
            try expect(abs(after.midX - before.midX - CGFloat(x) * points) < 0.01 &&
                       abs(after.midY - before.midY - CGFloat(y) * points) < 0.01 && canvas.zoom == zoom,
                       "Wheel and gesture events pan by the expected screen distance at the current zoom")
        }
        try check(.line, y: 1, points: 20)
        canvas.zoomBy(1.5)
        try check(.line, x: 2, y: -3, points: 20)
        try check(.pixel, y: -7, points: 2)
        try check(.pixel, x: -3, y: 7, points: 1, phase: .changed)
        try check(.pixel, y: 4, points: 1, momentum: .begin)
    }

    private static func verifyRightPan(_ editor: EditorController, in window: NSWindow) throws {
        let canvas = editor.surface.canvas
        canvas.fit()
        let selected = editor.activeTopicIDs
        guard let rootID = canvas.scene?.rootID else { throw Failure("The pan fixture is empty") }
        canvas.beginEditing(rootID)
        guard let field = inlineField(in: editor) else { throw Failure("Cannot locate the canvas position marker") }
        let original = field.convert(field.bounds, to: canvas).origin
        let start = CGPoint(x: 30, y: 55), end = CGPoint(x: 90, y: 111)
        window.sendEvent(mouse(.rightMouseDown, at: start, in: canvas))
        window.sendEvent(mouse(.rightMouseDragged, at: end, in: canvas))
        let moved = field.convert(field.bounds, to: canvas)
        try expect(abs(moved.minX - original.x - 60) < 1 && abs(moved.minY - original.y - 56) < 1,
                   "Right mouse drag pans the canvas while the button is held")
        window.sendEvent(mouse(.rightMouseUp, at: end, in: canvas))
        try expect(editor.activeTopicIDs == selected && inlineField(in: editor) === field,
                   "Releasing a right drag preserves topic selection and the inline editor")
        canvas.finishEditing(cancel: true)
        window.makeFirstResponder(canvas)
        canvas.fit()
    }

    private static func verifyOutlineView(_ editor: EditorController, document: MindDocument,
                                          in window: NSWindow, folder: URL) throws {
        let surface = editor.surface
        let root = document.workbook.sheets[0].root
        let structure = root["structureClass"] as? String
        surface.toggleOutlineView.performClick(nil)
        try expect(surface.isOutlineMode && surface.canvas.isHidden && surface.sidebar.frame.width == surface.bounds.width &&
                   surface.outline.numberOfRows > 1 && surface.outline.selectedRow == 0 &&
                   !surface.aiConnection.isHidden && !surface.share.isHidden && surface.layoutChoice.isHidden,
                   "The same selected map opens in a full-width document outline")
        try capture(surface, at: folder.appendingPathComponent("outline-preview.png"))
        editor.renameTopic()
        guard let input = window.firstResponder as? NSTextView,
              let cell = surface.outline.view(atColumn: 0, row: 0, makeIfNecessary: false) as? OutlineTopicCell else {
            throw Failure("The outline did not start its inline title editor")
        }
        input.insertText("大纲内编辑", replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        _ = editor.control(cell.heading, textView: input, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try expect(document.workbook.sheets[0].root.title == "大纲内编辑" && surface.outline.selectedRow == 0,
                   "Editing the outline updates the shared topic and preserves the selection")
        document.history.undo()
        let total = root.children().count
        surface.outline.keyDown(with: key(.keyDown, "\t", code: 48, in: window))
        try expect(document.workbook.sheets[0].root.children().count == total + 1 && window.firstResponder === surface.outline,
                   "Tab adds a child and stays in the outline")
        document.history.undo()
        surface.tabButtons[1].performClick(nil)
        try expect(surface.isOutlineMode && editor.sheetIndex == 1 && surface.outline.selectedRow == 0,
                   "Switching sheets retains the outline presentation")
        surface.tabButtons[0].performClick(nil)
        surface.toggleOutlineView.performClick(nil)
        try expect(!surface.isOutlineMode && !surface.canvas.isHidden && document.workbook.sheets[0].root.title == root.title &&
                   document.workbook.sheets[0].root["structureClass"] as? String == structure,
                   "Returning to the map restores its view and stored layout")
    }

    private static func captureTopic(_ editor: EditorController, id: String, at url: URL) throws {
        let canvas = editor.surface.canvas
        guard let rect = canvas.scene?.byID[id]?.rect else { throw Failure("Title layout fixture is missing") }
        let top = fittedPoint(rect.origin, in: canvas)
        let box = CGRect(x: top.x - 9, y: top.y - 9, width: rect.width * canvas.zoom + 18, height: rect.height * canvas.zoom + 18)
        canvas.displayIfNeeded()
        guard let image = canvas.bitmapImageRepForCachingDisplay(in: box) else { throw Failure("Cannot render title layout fixture") }
        canvas.cacheDisplay(in: box, to: image)
        guard let png = image.representation(using: .png, properties: [:]) else { throw Failure("Cannot encode title layout fixture") }
        try png.write(to: url)
    }

    private static func key(_ type: NSEvent.EventType, _ text: String, code: UInt16, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: text,
                         charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }

    private static func drag(_ canvas: MapCanvas, node id: String, to destination: CGPoint,
                             preview: (() throws -> Void)? = nil) throws {
        guard let source = canvas.scene?.byID[id]?.rect else { throw Failure("Missing draggable node") }
        let start = fittedPoint(CGPoint(x: source.midX, y: source.midY), in: canvas)
        let end = fittedPoint(destination, in: canvas)
        try expect(canvas.bounds.contains(start) && canvas.bounds.contains(end), "Pointer uses the real canvas bounds")
        canvas.mouseDown(with: mouse(.leftMouseDown, at: start, in: canvas))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: end, in: canvas))
        try preview?()
        canvas.mouseUp(with: mouse(.leftMouseUp, at: end, in: canvas))
    }

    private static func verifyNightMode(editor: EditorController, folder: URL) throws {
        let oldAppearance = NSApp.appearance
        let defaults = UserDefaults.standard
        let key = MozhiApp.nightModePreference
        let oldPreference = defaults.object(forKey: key)
        defer {
            NSApp.appearance = oldAppearance
            defaults.set(oldPreference, forKey: key)
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        let lightPNG = try editor.surface.canvas.export("png")
        editor.surface.toggleAppearance.performClick(nil)
        try expect(NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua &&
                   defaults.bool(forKey: key), "The toolbar switches the app to night mode and stores the preference")
        try capture(editor.surface, at: folder.appendingPathComponent("editor-night.png"))
        let darkPNG = try editor.surface.canvas.export("png")
        try expect(darkPNG == lightPNG, "Night mode does not recolor PNG exports")
        editor.surface.toggleAppearance.performClick(nil)
        try expect(NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua &&
                   !defaults.bool(forKey: key), "The same control restores the light theme")
    }

    private static func verifyWindowZoom(_ window: NSWindow, surface: EditorSurface) throws {
        let original = window.frame
        guard let available = window.screen?.visibleFrame,
              available.width > original.width + 8 || available.height > original.height + 8 else { return }
        func doubleClickToolbar() throws {
            surface.layoutSubtreeIfNeeded()
            let x = (surface.openFile.frame.maxX + surface.child.frame.minX) / 2
            let anchor = CGPoint(x: x, y: surface.child.frame.midY)
            guard let click = NSEvent.mouseEvent(with: .leftMouseDown, location: surface.convert(anchor, to: nil),
                                                 modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 1, clickCount: 2, pressure: 1) else {
                throw Failure("Could not create a titlebar double-click")
            }
            window.sendEvent(click)
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        }
        try doubleClickToolbar()
        try expect(window.frame.width > original.width || window.frame.height > original.height,
                   "Double-clicking blank toolbar space enlarges the window")
        try doubleClickToolbar()
        try expect(window.frame == original, "A second toolbar double-click restores the prior window bounds")
    }

    private static func fittedPoint(_ point: CGPoint, in canvas: MapCanvas) -> CGPoint {
        let scene = canvas.scene?.bounds ?? .zero
        return CGPoint(x: canvas.bounds.midX + (point.x - scene.midX) * canvas.zoom,
                       y: canvas.bounds.midY + (point.y - scene.midY) * canvas.zoom)
    }

    private static func mouse(_ type: NSEvent.EventType, at point: CGPoint, in canvas: NSView,
                              clicks: Int = 1, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: modifiers,
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: canvas.window?.windowNumber ?? 0,
                           context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
    }

    private static func capture(_ view: NSView, at url: URL) throws {
        view.displayIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("Could not allocate UI capture") }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { throw Failure("Could not encode UI capture") }
        try data.write(to: url)
    }
}
