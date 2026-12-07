import AppKit
import CoreFoundation

private struct MCPArguments {
    let values: MapObject

    func text(_ key: String, limit: Int, allowEmpty: Bool = false) throws -> String? {
        guard let raw = values[key] else { return nil }
        guard let value = raw as? String, value.utf8.count <= limit,
              allowEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPFailure("参数 \(key) 需要有效的文字，最多 \(limit) 个 UTF-8 字节。")
        }
        return value
    }

    func required(_ key: String, limit: Int, allowEmpty: Bool = false) throws -> String {
        guard let value = try text(key, limit: limit, allowEmpty: allowEmpty) else {
            throw MCPFailure("缺少参数 \(key)。")
        }
        return value
    }

    func integer(_ key: String, within range: ClosedRange<Int>) throws -> Int? {
        guard let raw = values[key] else { return nil }
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int(exactly: number.doubleValue), range.contains(value) else {
            throw MCPFailure("参数 \(key) 需要在 \(range.lowerBound) 至 \(range.upperBound) 之间的整数。")
        }
        return value
    }

    func boolean(_ key: String) throws -> Bool? {
        guard let raw = values[key] else { return nil }
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
            throw MCPFailure("参数 \(key) 需要布尔值。")
        }
        return value.boolValue
    }

    func strings(_ key: String, count: ClosedRange<Int>, bytes: Int) throws -> [String]? {
        guard let raw = values[key] else { return nil }
        guard let list = raw as? [String], count.contains(list.count), list.allSatisfy({ $0.utf8.count <= bytes }) else {
            throw MCPFailure("参数 \(key) 需要有效的文字列表。")
        }
        return list
    }
}

enum MCPDocuments {
    private static let preference = "allowLocalMCP"
    typealias Response = (MapObject) -> Void

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: preference) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: preference) }
    }

    static func handle(_ request: MapObject, reply: @escaping Response) {
        guard enabled else { reply(["error": "墨枝的本地 AI 控制已暂停。可以在工具栏的「AI 连接」中重新开启。"]); return }
        guard let name = request["tool"] as? String, let tool = MozhiMCPTool(rawValue: name),
              let fields = request["arguments"] as? MapObject else {
            reply(["error": "无法识别请求的墨枝工具。"])
            return
        }
        let arguments = MCPArguments(values: fields)
        do {
            switch tool {
            case .list:
                reply(["result": ["documents": documents.map(describe)]])
            case .open:
                try open(arguments, reply: reply)
            case .create:
                reply(["result": try create(arguments)])
            case .read:
                let document = try resolve(arguments)
                let index = try sheetIndex(document, arguments)
                reply(["result": try read(document, sheetIndex: index, arguments)])
            case .preview:
                let document = try resolve(arguments)
                reply(try preview(document, sheetIndex: sheetIndex(document, arguments), arguments))
            case .edit:
                reply(["result": try edit(resolve(arguments), arguments)])
            case .focus:
                reply(["result": try focus(resolve(arguments), arguments)])
            case .save:
                try save(resolve(arguments), arguments, reply: reply)
            case .close:
                let document = try resolve(arguments)
                guard document.windowControllers.isEmpty else { throw MCPFailure("请在墨枝窗口中关闭这份导图。") }
                guard !document.isDocumentEdited else { throw MCPFailure("导图还有未保存的修改，请先保存。") }
                document.close()
                reply(["result": ["documentId": document.mcpID, "closed": true]])
            }
        } catch {
            reply(["error": error.localizedDescription])
        }
    }

    private static var documents: [MindDocument] {
        NSDocumentController.shared.documents.compactMap { $0 as? MindDocument }
    }

    private static var activeDocument: MindDocument? {
        let openDocuments = documents
        if openDocuments.count == 1 { return openDocuments.first }
        guard openDocuments.allSatisfy({ !$0.windowControllers.isEmpty }) else { return nil }
        if let current = NSDocumentController.shared.currentDocument as? MindDocument { return current }
        return NSApp.orderedWindows.lazy.filter(\.isVisible).compactMap { $0.windowController?.document as? MindDocument }.first
    }

    private static func editor(of document: MindDocument) -> EditorController? {
        document.windowControllers.first as? EditorController
    }

    private static func windowVisible(_ document: MindDocument) -> Bool {
        document.windowControllers.contains { $0.window?.isVisible == true && $0.window?.isMiniaturized == false }
    }

    private static func showWindow(_ document: MindDocument) {
        document.showWindows()
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func requireNoDraft(_ document: MindDocument) throws {
        if editor(of: document)?.hasPendingManualEdit == true {
            throw MCPFailure("这份导图正在手动编辑，请先完成或取消当前输入。读取和预览仍可使用。")
        }
    }

    private static func resolve(_ arguments: MCPArguments) throws -> MindDocument {
        if let id = try arguments.text("documentId", limit: 400) {
            guard let document = documents.first(where: { $0.mcpID == id }) else {
                throw MCPFailure("找不到这个打开的文档。请重新查询文档列表。")
            }
            return document
        }
        guard let document = activeDocument else {
            throw MCPFailure("墨枝没有可确定的当前文档。请指定文档 ID、打开 .xmind 或新建导图。")
        }
        return document
    }

    private static func sheetIndex(_ document: MindDocument, _ arguments: MCPArguments) throws -> Int {
        if let id = try arguments.text("sheetId", limit: 400) {
            guard let match = document.workbook.sheets.firstIndex(where: { $0.id == id }) else {
                throw MCPFailure("指定的画布不在这份导图中。")
            }
            return match
        }
        return currentSheetIndex(document)
    }

    private static func currentSheetIndex(_ document: MindDocument) -> Int {
        if let editor = editor(of: document) { return editor.sheetIndex }
        return document.workbook.sheets.firstIndex { $0.id == document.mcpLocation?.sheetID } ?? 0
    }

    private static func backgroundSelection(_ document: MindDocument, at index: Int) -> String? {
        guard let location = document.mcpLocation, location.sheetID == document.workbook.sheets[index].id,
              document.workbook.topic(location.topicID, in: index) != nil else { return nil }
        return location.topicID
    }

    private static func describe(_ document: MindDocument) -> MapObject {
        let edit = editor(of: document)
        let index = currentSheetIndex(document)
        let sheet = document.workbook.sheets[index]
        let selection = edit?.activeTopicIDs.sorted() ?? [backgroundSelection(document, at: index) ?? sheet.root.id]
        return ["documentId": document.mcpID, "title": document.displayName ?? "未命名",
                "path": document.fileURL?.path as Any? ?? NSNull(), "active": activeDocument === document,
                "dirty": document.isDocumentEdited, "revision": document.mcpRevision, "activeSheetId": sheet.id,
                "selectedTopicIds": selection, "windowVisible": windowVisible(document),
                "sheets": document.workbook.sheets.map { ["sheetId": $0.id, "title": $0.title, "rootTopicId": $0.root.id] }]
    }

    private static func xmindURL(_ value: String) throws -> URL {
        guard value.hasPrefix("/"), !value.utf8.contains(0) else { throw MCPFailure("请提供本地 .xmind 文件的绝对路径。") }
        let url = URL(fileURLWithPath: value).standardizedFileURL
        guard url.pathExtension.lowercased() == "xmind" else { throw MCPFailure("文件名需要以 .xmind 结尾。") }
        return url
    }

    private static func open(_ arguments: MCPArguments, reply: @escaping Response) throws {
        let url = try xmindURL(arguments.required("path", limit: 8_000))
        let show = try arguments.boolean("show") ?? false
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard properties.isRegularFile == true else { throw MCPFailure("指定路径不是可打开的 .xmind 文件。") }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: false) { document, _, error in
            if let error { reply(["error": error.localizedDescription]); return }
            guard let document = document as? MindDocument else { reply(["error": "墨枝无法打开这份导图。"]); return }
            if show { showWindow(document) }
            reply(["result": describe(document)])
        }
    }

    private static func create(_ arguments: MCPArguments) throws -> MapObject {
        let title = try arguments.required("title", limit: 8_000)
        let sheetTitle = try arguments.text("sheetTitle", limit: 400) ?? "画布 1"
        let show = try arguments.boolean("show") ?? false
        guard let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(false) as? MindDocument else {
            throw MCPFailure("墨枝无法新建导图。")
        }
        document.change("新建导图") { workbook in
            workbook.sheets[0]["title"] = sheetTitle
            workbook.sheets[0]["rootTopic"] = workbook.sheets[0].root.merging(["title": title]) { _, updated in updated }
            return true
        }
        if show { showWindow(document) }
        return describe(document)
    }

    private static func focus(_ document: MindDocument, _ arguments: MCPArguments) throws -> MapObject {
        let index = try sheetIndex(document, arguments)
        let topicID = try arguments.required("topicId", limit: 400)
        let show = try arguments.boolean("show") ?? false
        guard document.workbook.topic(topicID, in: index) != nil else { throw MCPFailure("找不到指定的主题。") }
        try requireNoDraft(document)
        let sheetID = document.workbook.sheets[index].id
        if let editor = editor(of: document) { editor.focusMCPTopic(topicID, sheetID: sheetID) }
        else { document.mcpLocation = (sheetID, topicID) }
        if show { showWindow(document) }
        return ["documentId": document.mcpID, "sheetId": sheetID, "topicId": topicID, "windowVisible": windowVisible(document)]
    }

    private static func preview(_ document: MindDocument, sheetIndex: Int, _ arguments: MCPArguments) throws -> MapObject {
        let maxDimension = try arguments.integer("maxDimension", within: MozhiMCPTool.previewSizeRange) ?? 1200
        let appearance: NSAppearance
        switch try arguments.text("theme", limit: 16) ?? "current" {
        case "current": appearance = editor(of: document)?.window?.effectiveAppearance ?? NSApp.effectiveAppearance
        case "light": appearance = NSAppearance(named: .aqua) ?? NSApp.effectiveAppearance
        case "dark": appearance = NSAppearance(named: .darkAqua) ?? NSApp.effectiveAppearance
        default: throw MCPFailure("预览主题需要为 current、light 或 dark。")
        }
        let sheet = document.workbook.sheets[sheetIndex]
        let liveEditor = editor(of: document).flatMap { $0.sheetIndex == sheetIndex ? $0 : nil }
        let scene: MapScene
        let selection: Set<String>
        if let liveEditor, let committed = liveEditor.surface.canvas.documentScene {
            scene = committed
            selection = liveEditor.activeTopicIDs
        } else {
            let selected = backgroundSelection(document, at: sheetIndex) ?? sheet.root.id
            selection = [selected]
            scene = MapScene(sheet: sheet, expanded: document.workbook.foldedAncestors(of: selected, in: sheetIndex), image: document.image(for:))
        }
        let image = try MapCanvas.preview(scene, selection: selection, appearance: appearance, maxDimension: maxDimension)
        return ["result": ["documentId": document.mcpID, "sheetId": sheet.id, "revision": document.mcpRevision,
                           "windowVisible": windowVisible(document), "width": image.width, "height": image.height],
                "image": ["type": "image", "mimeType": "image/png", "data": image.data.base64EncodedString()]]
    }

    private static func save(_ document: MindDocument, _ arguments: MCPArguments, reply: @escaping Response) throws {
        try requireNoDraft(document)
        let requested = try arguments.text("path", limit: 8_000).map(xmindURL)
        guard let url = requested ?? document.fileURL else {
            throw MCPFailure("未命名文档需要提供 .xmind 保存路径。")
        }
        let finish: (Error?) -> Void = { error in
            if let error { reply(["error": error.localizedDescription]) }
            else { reply(["result": describe(document)]) }
        }
        if let current = document.fileURL, current.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() {
            document.save(to: current, ofType: MindDocument.xmindType, for: .saveOperation, completionHandler: finish)
        } else {
            guard NSDocumentController.shared.document(for: url) == nil else { throw MCPFailure("指定路径已经在墨枝中打开。") }
            document.performAsynchronousFileAccess { finishAccess in
                let error: Error?
                do { try document.writeNewFile(at: url); error = nil }
                catch let failure { error = failure }
                finishAccess()
                finish(error)
            }
        }
    }

    private static func read(_ document: MindDocument, sheetIndex: Int, _ arguments: MCPArguments) throws -> MapObject {
        let sheet = document.workbook.sheets[sheetIndex]
        let rootID = try arguments.text("topicId", limit: 400) ?? sheet.root.id
        guard let path = document.workbook.path(to: rootID, in: sheetIndex) else { throw MCPFailure("找不到请求的主题。") }
        let topic = path.reduce(sheet.root) { $0.children($1.group)[$1.index] }
        let parent = path.isEmpty ? nil : path.dropLast().reduce(sheet.root) { $0.children($1.group)[$1.index] }.id
        let query = try arguments.text("query", limit: 400)
        let depth = try arguments.integer("depth", within: 0...191) ?? (query == nil ? 3 : 191)
        let limit = try arguments.integer("limit", within: 1...300) ?? 100
        let offset = try arguments.integer("offset", within: 0...120_000) ?? 0
        let groups = ["attached", "detached", "summary"]
        var pending: [(topic: MapObject, parent: String?, group: String, depth: Int)] = [(topic, parent, path.last?.group ?? "root", 0)]
        var topics: [MapObject] = []
        var total = 0
        while let node = pending.popLast() {
            if query.map({ term in
                node.topic.title.localizedCaseInsensitiveContains(term) || node.topic.noteText.localizedCaseInsensitiveContains(term)
                    || node.topic.labels.contains { $0.localizedCaseInsensitiveContains(term) }
            }) ?? true {
                if total >= offset && topics.count < limit {
                    topics.append(readTopic(node.topic, parent: node.parent, group: node.group,
                                            depth: node.depth, fullNotes: limit == 1 || depth == 0))
                }
                total += 1
            }
            if node.depth < depth {
                for group in groups.reversed() {
                    pending.append(contentsOf: node.topic.children(group).reversed().map { ($0, node.topic.id, group, node.depth + 1) })
                }
            }
        }
        let pageIDs = Set(topics.compactMap { $0["topicId"] as? String })
        let related = sheet.relationships.filter {
            pageIDs.contains($0["end1Id"] as? String ?? "") || pageIDs.contains($0["end2Id"] as? String ?? "")
        }
        let relationships: [MapObject] = related.prefix(300).map { [
            "id": $0.id, "title": String($0.title.prefix(200)),
            "fromId": $0["end1Id"] as? String ?? "", "toId": $0["end2Id"] as? String ?? ""
        ] }
        return ["documentId": document.mcpID, "sheetId": sheet.id, "sheetTitle": sheet.title, "rootTopicId": sheet.root.id,
                "revision": document.mcpRevision, "layout": MCPBatch.layoutName(for: sheet.root.mapLayout), "total": total,
                "nextOffset": offset + topics.count < total ? (offset + topics.count) as Any : NSNull(),
                "topics": topics, "relationships": relationships, "relationshipCount": related.count]
    }

    private static func readTopic(_ topic: MapObject, parent: String?, group: String, depth: Int, fullNotes: Bool) -> MapObject {
        let note = topic.noteText
        let excerpt = String(note.prefix(fullNotes ? 24_000 : 800))
        var entry: MapObject = ["topicId": topic.id, "title": String(topic.title.prefix(1_000)),
                                "parentId": parent as Any? ?? NSNull(), "group": group, "depth": depth, "folded": topic.isFolded,
                                "childCount": topic.children().count + topic.children("detached").count + topic.children("summary").count]
        if !note.isEmpty { entry["notes"] = excerpt; entry["notesTruncated"] = excerpt != note }
        if !topic.labels.isEmpty { entry["labels"] = topic.labels.prefix(30).map { String($0.prefix(100)) } }
        if let path = topic.imagePath {
            var image: MapObject = ["path": path]
            if let record = topic["image"] as? MapObject {
                image["width"] = record["width"] as? Double
                image["height"] = record["height"] as? Double
            }
            entry["image"] = image
        }
        if !topic.link.isEmpty { entry["link"] = topic.link }
        if let records = topic["boundaries"] as? [MapObject], !records.isEmpty {
            entry["boundaries"] = records.prefix(30).map { ["id": $0.id, "title": String($0.title.prefix(200)), "range": $0["range"] as? String ?? ""] }
        }
        if let records = topic["summaries"] as? [MapObject], !records.isEmpty {
            entry["summaries"] = records.prefix(30).map { ["topicId": $0["topicId"] as? String ?? "", "range": $0["range"] as? String ?? ""] }
        }
        return entry
    }

    private static func edit(_ document: MindDocument, _ arguments: MCPArguments) throws -> MapObject {
        guard let operations = arguments.values["operations"] as? [MapObject], (1...200).contains(operations.count) else {
            throw MCPFailure("每次编辑需要 1 至 200 条操作。")
        }
        try requireNoDraft(document)
        if let expected = try arguments.integer("expectedRevision", within: 0...Int.max), expected != document.mcpRevision {
            throw MCPFailure("导图自上次读取后已变更。请读取当前内容和 revision 后再编辑。")
        }
        let start = try sheetIndex(document, arguments)
        var batch = MCPBatch(workbook: document.workbook, sheetIndex: start)
        let results = try batch.apply(operations)
        if batch.changed {
            _ = try Workbook.validated(batch.workbook.sheets)
            document.change("AI 批量编辑") { workbook in workbook = batch.workbook; return true }
        }
        return ["documentId": document.mcpID, "sheetId": batch.workbook.sheets[batch.sheetIndex].id,
                "revision": document.mcpRevision, "changed": batch.changed, "results": results, "refs": batch.references]
    }
}

private struct MCPBatch {
    var workbook: Workbook
    var sheetIndex: Int
    private(set) var changed = false
    private(set) var references: [String: String] = [:]

    private static let layouts: [String: MapLayout] = [
        "balanced": .balanced, "right": .right, "left": .left, "down": .down, "timeline": .timeline
    ]

    static func layoutName(for layout: MapLayout) -> String {
        layouts.first(where: { $0.value == layout })?.key ?? "balanced"
    }

    mutating func apply(_ operations: [MapObject]) throws -> [MapObject] {
        var results: [MapObject] = []
        for (index, operation) in operations.enumerated() {
            do { results.append(try apply(MCPArguments(values: operation))) }
            catch { throw MCPFailure("第 \(index + 1) 条操作失败：\(error.localizedDescription)") }
        }
        return results
    }

    private func topic(_ value: String) throws -> MapObject {
        let id: String
        if value.hasPrefix("$") {
            guard let existing = references[String(value.dropFirst())] else { throw MCPFailure("找不到批次内的引用 \(value)。") }
            id = existing
        } else { id = value }
        guard let topic = workbook.topic(id, in: sheetIndex) else { throw MCPFailure("主题 \(value) 不在当前画布中。") }
        return topic
    }

    private mutating func remember(_ id: String, arguments: MCPArguments) throws {
        guard let name = try arguments.text("ref", limit: 64) else { return }
        guard !name.hasPrefix("$"), references[name] == nil else { throw MCPFailure("ref 需要唯一，且开头不能带 $。") }
        references[name] = id
    }

    private mutating func apply(_ arguments: MCPArguments) throws -> MapObject {
        let operation = try arguments.required("op", limit: 32)
        let root = workbook.sheets[sheetIndex].root
        var result: MapObject = ["op": operation]
        var edited = true
        switch operation {
        case "add_topic":
            let title = try arguments.required("title", limit: 8_000)
            let parent = try arguments.text("parentId", limit: 400).map(topic) ?? root
            let created = newTopic(title)
            workbook.insert([created], after: parent.id, in: sheetIndex, sibling: false)
            guard workbook.path(to: created.id, in: sheetIndex) != nil else { throw MCPFailure("主题层级已达到可保存的上限。") }
            try remember(created.id, arguments: arguments)
            result["topicId"] = created.id
            result["parentId"] = parent.id
        case "update_topic":
            let previous = try topic(arguments.required("topicId", limit: 400))
            let title = try arguments.text("title", limit: 8_000, allowEmpty: true)
            let notes = try arguments.text("notes", limit: 96_000, allowEmpty: true)
            let labels = try arguments.strings("labels", count: 0...30, bytes: 400)
            let link = try arguments.text("link", limit: 8_000, allowEmpty: true)
            if let link, !link.isEmpty, !TopicLink.canOpen(link) { throw MCPFailure("链接地址无效。") }
            let folded = try arguments.boolean("folded")
            guard title != nil || notes != nil || labels != nil || link != nil || folded != nil else {
                throw MCPFailure("请指定需要更新的内容。")
            }
            edited = (title != nil && title != previous.title) || (notes != nil && notes != previous.noteText)
                || (labels != nil && labels != previous.labels) || (folded != nil && folded != previous.isFolded)
                || (link != nil && link != previous.link)
            if let link, link != previous.link, !workbook.setLink(link, on: previous.id, in: sheetIndex) {
                throw MCPFailure("主题层级已满，无法为原附件保留子主题。")
            }
            if edited {
                workbook.edit(previous.id, in: sheetIndex) { entry in
                    if let title { entry["title"] = title }
                    if let notes, notes != previous.noteText { entry.setPlainNotes(notes) }
                    if let labels { entry["labels"] = labels.isEmpty ? nil : labels }
                    if let folded { entry["branch"] = folded ? "folded" : nil }
                }
            }
            result["topicId"] = previous.id
        case "move_topic":
            let source = try topic(arguments.required("topicId", limit: 400))
            let target = try topic(arguments.required("targetId", limit: 400))
            let placement: Workbook.DropPlacement
            switch try arguments.text("placement", limit: 12) ?? "inside" {
            case "inside": placement = .inside
            case "before": placement = .before
            case "after": placement = .after
            default: throw MCPFailure("placement 需要是 inside、before 或 after。")
            }
            guard workbook.canMove(source.id, to: target.id, placement: placement, in: sheetIndex) else {
                throw MCPFailure("该主题不能移动到指定位置。")
            }
            edited = workbook.move(source.id, to: target.id, placement: placement, in: sheetIndex)
            result["topicId"] = source.id
        case "delete_topic":
            let removed = try topic(arguments.required("topicId", limit: 400))
            guard workbook.remove(removed.id, in: sheetIndex) != nil else { throw MCPFailure("中心主题不能删除。") }
            result["topicId"] = removed.id
        case "set_layout":
            let name = try arguments.required("layout", limit: 16)
            guard let layout = Self.layouts[name] else { throw MCPFailure("不支持这个导图布局。") }
            edited = root.mapLayout != layout
            if edited { workbook.edit(root.id, in: sheetIndex) { $0["structureClass"] = layout.rawValue } }
            result["layout"] = name
        case "add_sheet":
            let title = try arguments.required("title", limit: 400)
            let center = newTopic(try arguments.text("rootTitle", limit: 8_000) ?? "中心主题")
            let sheet = newSheet(title, root: center)
            workbook.sheets.append(sheet)
            sheetIndex = workbook.sheets.count - 1
            try remember(center.id, arguments: arguments)
            result["sheetId"] = sheet.id
            result["topicId"] = center.id
        case "rename_sheet":
            let title = try arguments.required("title", limit: 400)
            edited = workbook.sheets[sheetIndex].title != title
            workbook.sheets[sheetIndex]["title"] = title
        case "add_relationship":
            let from = try topic(arguments.required("fromId", limit: 400)).id
            let to = try topic(arguments.required("toId", limit: 400)).id
            guard from != to else { throw MCPFailure("关联线需要两个不同的主题。") }
            let title = try arguments.text("title", limit: 800, allowEmpty: true)
            var relationships = workbook.sheets[sheetIndex].relationships
            if let index = relationships.firstIndex(where: {
                let start = $0["end1Id"] as? String, end = $0["end2Id"] as? String
                return (start == from && end == to) || (start == to && end == from)
            }) {
                edited = title.map { $0 != relationships[index].title } ?? false
                if edited { relationships[index]["title"] = title }
                result["relationshipId"] = relationships[index].id
            } else {
                let id = mapID()
                relationships.append(["id": id, "class": "relationship", "title": title ?? "", "end1Id": from, "end2Id": to])
                result["relationshipId"] = id
            }
            if edited { workbook.sheets[sheetIndex]["relationships"] = relationships }
        case "add_boundary", "add_summary":
            guard let ids = try arguments.strings("topicIds", count: 1...200, bytes: 400) else { throw MCPFailure("缺少 topicIds。") }
            let selected = Set(try ids.map { try topic($0).id })
            guard let span = workbook.annotationSpan(for: selected, in: sheetIndex) else {
                throw MCPFailure("请选择一组同级且连续的主题。")
            }
            let title = try arguments.text("title", limit: 800, allowEmpty: true)
            if operation == "add_summary" {
                let id = workbook.addSummary(span, in: sheetIndex)
                if let title { workbook.edit(id, in: sheetIndex) { $0["title"] = title } }
                try remember(id, arguments: arguments)
                result["topicId"] = id
            } else {
                let id = workbook.addBoundary(span, in: sheetIndex)
                if let title {
                    workbook.edit(span.parentID, in: sheetIndex) { owner in
                        var records = owner["boundaries"] as? [MapObject] ?? []
                        if let match = records.firstIndex(where: { $0.id == id }) {
                            records[match]["title"] = title
                            owner["boundaries"] = records
                        }
                    }
                }
                result["boundaryId"] = id
            }
        default: throw MCPFailure("不支持操作 \(operation)。")
        }
        changed = changed || edited
        result["changed"] = edited
        if result["sheetId"] == nil { result["sheetId"] = workbook.sheets[sheetIndex].id }
        return result
    }
}
