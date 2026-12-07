import Foundation

struct XMindFile {
    private static let contentLimit = 48 * 1024 * 1024
    private static let manifestLimit = 4 * 1024 * 1024
    static let imageLimit = 24 * 1024 * 1024
    static let attachmentLimit = 512 * 1024 * 1024
    private let original: ZipArchive?
    private let legacyXML: Data?

    var isLegacy: Bool { legacyXML != nil }

    init() {
        original = nil
        legacyXML = nil
    }

    init(data: Data, workbook: inout Workbook) throws {
        let zip = try ZipArchive(data)
        if let content = try zip.read("content.json", limit: Self.contentLimit) {
            guard let worksheets = (try? JSONSerialization.jsonObject(with: content)) as? [MapObject] else {
                if let manifest = try? zip.read("manifest.json", limit: 4 * 1024 * 1024),
                   let text = String(data: manifest, encoding: .utf8),
                   text.localizedCaseInsensitiveContains("encryption") { throw MapFileError.encrypted }
                throw MapFileError.invalidWorkbook
            }
            workbook = try Workbook.validated(worksheets)
            legacyXML = nil
        } else if let content = try zip.read("content.xml", limit: Self.contentLimit) {
            workbook = try LegacyXMind.read(content)
            legacyXML = content
        } else {
            throw MapFileError.invalidWorkbook
        }
        original = zip
    }

    func encode(_ workbook: Workbook) throws -> Data {
        let archiveNames = original?.names ?? []
        let ownedPaths = archiveNames.filter { $0.hasPrefix("resources/mozhi-") || $0.hasPrefix("attachments/mozhi-") }
        let referenced = workbook.embeddedAssets.isEmpty && ownedPaths.isEmpty ? [] : workbook.referencedAssets()
        let assets = workbook.embeddedAssets.filter { referenced.contains($0.key) }
        let removed = Set(ownedPaths).subtracting(referenced)
        var replacements = assets.mapValues(\.data)
        let changesManifest = !assets.isEmpty || !removed.isEmpty
        if let legacyXML {
            replacements["content.xml"] = try LegacyXMind.write(workbook, preserving: legacyXML)
            if changesManifest {
                let path = "META-INF/manifest.xml"
                replacements[path] = try LegacyXMind.updateManifest(try original?.read(path, limit: Self.manifestLimit),
                                                                  assets: assets, removing: removed)
            }
            return try ZipArchive.write(replacing: replacements, removing: removed, in: original)
        }
        replacements["content.json"] = try JSONSerialization.data(withJSONObject: workbook.sheets, options: [.sortedKeys])
        if original == nil {
            let metadata: MapObject = [
                "creator": ["name": "墨枝", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2"],
                "dataStructureVersion": "2",
                "activeSheetId": workbook.sheets.first?.id ?? ""
            ]
            replacements["metadata.json"] = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
        }
        if original == nil || changesManifest {
            let base = try original?.read("manifest.json", limit: Self.manifestLimit)
            var manifest = base.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? MapObject } ?? [:]
            var entries = manifest["file-entries"] as? MapObject ?? [:]
            if entries["content.json"] == nil { entries["content.json"] = MapObject() }
            if entries["metadata.json"] == nil && (original == nil || archiveNames.contains("metadata.json")) {
                entries["metadata.json"] = MapObject()
            }
            for path in removed { entries[path] = nil }
            for (path, asset) in assets { entries[path] = ["media-type": asset.mediaType] }
            manifest["file-entries"] = entries
            replacements["manifest.json"] = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        }
        return try ZipArchive.write(replacing: replacements, removing: removed, in: original)
    }

    func imageData(at path: String) -> Data? {
        try? resourceData(at: path, limit: Self.imageLimit)
    }

    func attachmentData(at path: String) throws -> Data? {
        try resourceData(at: path, limit: Self.attachmentLimit)
    }

    private func resourceData(at path: String, limit: Int) throws -> Data? {
        guard path.hasPrefix("resources/") || path.hasPrefix("attachments/") else { return nil }
        if let data = try original?.read(path, limit: limit) { return data }
        guard let decoded = path.removingPercentEncoding, decoded != path else { return nil }
        return try original?.read(decoded, limit: limit)
    }
}

private enum LegacyXMind {
    private static let groups = ["attached", "detached", "summary"]

    static func read(_ data: Data) throws -> Workbook {
        let document = try xml(data)
        guard let root = document.rootElement(), root.localName == "xmap-content" else {
            throw MapFileError.invalidWorkbook
        }
        let sheets = try elements(root, "sheet").map { sheet -> MapObject in
            guard let root = element(sheet, "topic") else { throw MapFileError.invalidWorkbook }
            var result: MapObject = [
                "id": attribute(sheet, "id") ?? mapID(), "class": "sheet",
                "title": element(sheet, "title")?.stringValue ?? "",
                "rootTopic": try topic(root, depth: 0)
            ]
            if let relations = element(sheet, "relationships") {
                result["relationships"] = elements(relations, "relationship").map { relation -> MapObject in
                    var record: MapObject = [
                        "id": attribute(relation, "id") ?? mapID(), "class": "relationship",
                        "end1Id": attribute(relation, "end1") ?? "", "end2Id": attribute(relation, "end2") ?? "",
                        "title": element(relation, "title")?.stringValue ?? ""
                    ]
                    var points: MapObject = [:]
                    for i in 0...1 {
                        if let x = attribute(relation, "mozhi-control-\(i)-x").flatMap(Double.init),
                           let y = attribute(relation, "mozhi-control-\(i)-y").flatMap(Double.init) {
                            points[String(i)] = ["x": x, "y": y]
                        }
                    }
                    if !points.isEmpty { record["controlPoints"] = points }
                    return record
                }
            }
            return result
        }
        return try Workbook.validated(sheets)
    }

    private static func topic(_ node: XMLElement, depth: Int) throws -> MapObject {
        guard depth < 192 else { throw MapFileError.oversized }
        var result: MapObject = [
            "id": attribute(node, "id") ?? mapID(),
            "class": "topic", "title": element(node, "title")?.stringValue ?? ""
        ]
        result["structureClass"] = attribute(node, "structure-class")
        result["mozhiRightTopicCount"] = attribute(node, "mozhi-right-topic-count").flatMap(Int.init)
        result["href"] = attribute(node, "xlink:href")
        result["branch"] = attribute(node, "branch")
        if let elementNotes = element(node, "notes") {
            var notes: MapObject = [:]
            if let plain = element(elementNotes, "plain")?.stringValue { notes["plain"] = ["content": plain] }
            if let html = element(elementNotes, "html") { notes["html"] = ["content": html.xmlString] }
            if !notes.isEmpty { result["notes"] = notes }
        }
        if let labels = element(node, "labels") {
            result["labels"] = elements(labels, "label").compactMap(\.stringValue)
        }
        if let markers = element(node, "marker-refs") {
            result["markers"] = elements(markers, "marker-ref").compactMap { marker in
                attribute(marker, "marker-id").map { ["markerId": $0] }
            }
        }
        if let position = element(node, "position"),
           let x = attribute(position, "svg:x").flatMap(Double.init),
           let y = attribute(position, "svg:y").flatMap(Double.init) {
            result["position"] = ["x": x, "y": y]
        }
        if let image = element(node, "img"), let source = attribute(image, "xhtml:src") ?? attribute(image, "src") {
            var record: MapObject = ["src": source]
            record["width"] = attribute(image, "svg:width").flatMap(Double.init)
            record["height"] = attribute(image, "svg:height").flatMap(Double.init)
            result["image"] = record
        }
        var children: [String: [MapObject]] = [:]
        if let childContainer = element(node, "children") {
            for childList in elements(childContainer, "topics") {
                let group = attribute(childList, "type") ?? "attached"
                guard groups.contains(group) else { continue }
                children[group, default: []] += try elements(childList, "topic").map { try topic($0, depth: depth + 1) }
            }
        }
        if !children.isEmpty { result["children"] = children }
        for (containerName, itemName) in [("boundaries", "boundary"), ("summaries", "summary")] {
            if let container = element(node, containerName) {
                result[containerName] = elements(container, itemName).map { item -> MapObject in
                    var result: MapObject = ["id": attribute(item, "id") ?? mapID()]
                    result["range"] = attribute(item, "range")
                    result["topicId"] = attribute(item, "topic-id")
                    result["title"] = element(item, "title")?.stringValue
                    return result
                }
            }
        }
        return result
    }

    static func write(_ workbook: Workbook, preserving data: Data) throws -> Data {
        let document = try xml(data)
        guard let root = document.rootElement() else { throw MapFileError.invalidWorkbook }
        if root.namespace(forPrefix: "xlink") == nil {
            root.addNamespace(XMLNode.namespace(withName: "xlink", stringValue: "http://www.w3.org/1999/xlink") as! XMLNode)
        }
        if !workbook.embeddedAssets.isEmpty {
            for (name, uri) in [("xhtml", "http://www.w3.org/1999/xhtml"), ("svg", "http://www.w3.org/2000/svg"),
                                ("xlink", "http://www.w3.org/1999/xlink")] where root.namespaces?.contains(where: { $0.name == name }) != true {
                root.addNamespace(XMLNode.namespace(withName: name, stringValue: uri) as! XMLNode)
            }
        }
        var formerSheets: [String: XMLElement] = [:]
        var formerTopics: [String: [String: XMLElement]] = [:]
        for sheet in elements(root, "sheet") {
            if let id = attribute(sheet, "id") {
                formerSheets[id] = sheet
                var topics: [String: XMLElement] = [:]
                for topic in elements(sheet, "topic") { unnest(topic, into: &topics) }
                formerTopics[id] = topics
            }
            sheet.detach()
        }

        for sheet in workbook.sheets {
            let node = formerSheets[sheet.id] ?? XMLElement(name: "sheet")
            let rootTopic = try encodeTopic(sheet.root, former: formerTopics[sheet.id] ?? [:])
            setAttribute(node, "id", sheet.id)
            setText(node, "title", sheet.title)
            node.addChild(rootTopic)
            let oldContainer = element(node, "relationships")
            if !sheet.relationships.isEmpty || oldContainer != nil {
                let container = oldContainer ?? append(node, "relationships")
                let old = indexAndDetach(elements(container, "relationship"))
                for relation in sheet.relationships {
                    let item = old[relation.id] ?? XMLElement(name: "relationship")
                    setAttribute(item, "id", relation.id)
                    setAttribute(item, "end1", relation["end1Id"] as? String)
                    setAttribute(item, "end2", relation["end2Id"] as? String)
                    for i in 0...1 {
                        let point = RelationshipControls.point(in: relation, at: i)
                        setAttribute(item, "mozhi-control-\(i)-x", point.map { String(Double($0.x)) })
                        setAttribute(item, "mozhi-control-\(i)-y", point.map { String(Double($0.y)) })
                    }
                    if !relation.title.isEmpty || element(item, "title") != nil { setText(item, "title", relation.title) }
                    container.addChild(item)
                }
            }
            root.addChild(node)
        }
        return document.xmlData
    }

    static func updateManifest(_ data: Data?, assets: [String: EmbeddedAsset], removing removed: Set<String>) throws -> Data {
        let document: XMLDocument
        if let data { document = try xml(data) }
        else {
            let root = XMLElement(name: "manifest", uri: "urn:xmind:xmap:xmlns:manifest:1.0")
            document = XMLDocument(rootElement: root)
            let content = append(root, "file-entry")
            setAttribute(content, "full-path", "content.xml")
            setAttribute(content, "media-type", "text/xml")
        }
        guard let root = document.rootElement() else { throw MapFileError.invalidWorkbook }
        var retained = Set<String>()
        for entry in elements(root, "file-entry") {
            guard let path = attribute(entry, "full-path") else { continue }
            if removed.contains(path) { entry.detach() }
            else { retained.insert(path) }
        }
        for (path, asset) in assets.sorted(by: { $0.key < $1.key }) where !retained.contains(path) {
            let entry = append(root, "file-entry")
            setAttribute(entry, "full-path", path)
            setAttribute(entry, "media-type", asset.mediaType)
        }
        return document.xmlData
    }

    private static func unnest(_ topic: XMLElement, into result: inout [String: XMLElement]) {
        if let container = element(topic, "children") {
            for list in elements(container, "topics") where groups.contains(attribute(list, "type") ?? "attached") {
                for child in elements(list, "topic") { unnest(child, into: &result) }
            }
        }
        if let id = attribute(topic, "id") { result[id] = topic }
        topic.detach()
    }

    private static func encodeTopic(_ topic: MapObject, former: [String: XMLElement]) throws -> XMLElement {
        let node = former[topic.id] ?? XMLElement(name: "topic")
        setAttribute(node, "id", topic.id)
        setAttribute(node, "structure-class", topic["structureClass"] as? String)
        setAttribute(node, "mozhi-right-topic-count", (topic["mozhiRightTopicCount"] as? Int).map(String.init))
        setAttribute(node, "branch", topic["branch"] as? String)
        setAttribute(node, "xlink:href", topic.link.isEmpty ? nil : topic.link)
        setText(node, "title", topic.title)
        if let record = topic["image"] as? MapObject, let source = record["src"] as? String {
            let image = element(node, "img") ?? append(node, "xhtml:img")
            if (attribute(image, "xhtml:src") ?? attribute(image, "src")) != source {
                setAttribute(image, "xhtml:src", source)
            }
            if let width = record["width"] as? Double, let height = record["height"] as? Double {
                setAttribute(image, "svg:width", String(width))
                setAttribute(image, "svg:height", String(height))
            }
        } else if let image = element(node, "img"), attribute(image, "xhtml:src") != nil || attribute(image, "src") != nil {
            image.detach()
        }
        if let position = topic["position"] as? MapObject,
           let x = position["x"] as? Double, let y = position["y"] as? Double {
            let point = element(node, "position") ?? append(node, "position")
            if attribute(point, "svg:x").flatMap(Double.init) != x { setAttribute(point, "svg:x", String(x)) }
            if attribute(point, "svg:y").flatMap(Double.init) != y { setAttribute(point, "svg:y", String(y)) }
        } else {
            element(node, "position")?.detach()
        }

        let existingNotes = element(node, "notes")
        let plain = existingNotes.flatMap { element($0, "plain") }?.stringValue ?? ""
        let html = existingNotes.flatMap { element($0, "html") }
        let record = topic["notes"] as? MapObject
        let rich = (record?["html"] as? MapObject)?["content"]
        let replaceHTML = rich as? String != html?.xmlString || record?["ops"] != nil || rich is MapObject
        if plain != topic.noteText || replaceHTML {
            let notes = existingNotes ?? append(node, "notes")
            if replaceHTML {
                html?.detach()
                if rich != nil || record?["ops"] != nil { notes.addChild(TopicNotes.legacyHTML(topic)) }
            }
            if topic.noteText.isEmpty { element(notes, "plain")?.detach() }
            else { setText(notes, "plain", topic.noteText) }
        }

        let existingLabels = element(node, "labels")
        if existingLabels.map({ elements($0, "label").compactMap(\.stringValue) }) ?? [] != topic.labels {
            let labels = existingLabels ?? append(node, "labels")
            elements(labels, "label").forEach { $0.detach() }
            for label in topic.labels { append(labels, "label").stringValue = label }
        }

        let anyChildren = groups.contains { !topic.children($0).isEmpty }
        if let container = element(node, "children") ?? (anyChildren ? append(node, "children") : nil) {
            for group in groups {
                let children = topic.children(group)
                let lists = elements(container, "topics").filter { (attribute($0, "type") ?? "attached") == group }
                guard !children.isEmpty || !lists.isEmpty else { continue }
                let list = lists.first ?? append(container, "topics")
                setAttribute(list, "type", group)
                for child in children { list.addChild(try encodeTopic(child, former: former)) }
            }
        }

        for (containerName, itemName) in [("boundaries", "boundary"), ("summaries", "summary")] {
            let decorations = topic[containerName] as? [MapObject] ?? []
            guard let container = element(node, containerName) ?? (decorations.isEmpty ? nil : append(node, containerName)) else {
                continue
            }
            let old = indexAndDetach(elements(container, itemName))
            for decoration in decorations {
                let item = old[decoration.id] ?? XMLElement(name: itemName)
                setAttribute(item, "id", decoration.id)
                setAttribute(item, "range", decoration["range"] as? String)
                setAttribute(item, "topic-id", decoration["topicId"] as? String)
                if !decoration.title.isEmpty || element(item, "title") != nil { setText(item, "title", decoration.title) }
                container.addChild(item)
            }
        }
        return node
    }

    private static func xml(_ data: Data) throws -> XMLDocument {
        // XMind workbooks have no DTD. Reject it before handing input to the DOM parser.
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
        guard let text, !text.localizedCaseInsensitiveContains("<!DOCTYPE") else { throw MapFileError.invalidWorkbook }
        do {
            let xml = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveAll])
            if xml.dtd != nil { throw MapFileError.invalidWorkbook }
            return xml
        } catch { throw MapFileError.invalidWorkbook }
    }

    private static func indexAndDetach(_ nodes: [XMLElement]) -> [String: XMLElement] {
        var result: [String: XMLElement] = [:]
        for node in nodes {
            if let id = attribute(node, "id") { result[id] = node }
            node.detach()
        }
        return result
    }

    private static func elements(_ parent: XMLElement, _ name: String) -> [XMLElement] {
        (parent.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == name }
    }

    private static func element(_ parent: XMLElement, _ name: String) -> XMLElement? {
        elements(parent, name).first
    }

    @discardableResult
    private static func append(_ parent: XMLElement, _ name: String) -> XMLElement {
        let child = XMLElement(name: name)
        parent.addChild(child)
        return child
    }

    private static func attribute(_ node: XMLElement, _ name: String) -> String? {
        node.attribute(forName: name)?.stringValue
    }

    private static func setAttribute(_ node: XMLElement, _ name: String, _ value: String?) {
        if let attribute = node.attribute(forName: name) {
            if let value { attribute.stringValue = value }
            else { node.removeAttribute(forName: name) }
        } else if let value {
            node.addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode)
        }
    }

    private static func setText(_ node: XMLElement, _ name: String, _ text: String) {
        let tag = element(node, name) ?? append(node, name)
        if tag.stringValue != text { tag.stringValue = text }
    }
}
