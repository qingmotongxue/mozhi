import Foundation

typealias MapObject = [String: Any]

enum MapLayout: String, CaseIterable {
    case balanced = "org.xmind.ui.map.unbalanced"
    case right = "org.xmind.ui.logic.right"
    case left = "org.xmind.ui.logic.left"
    case down = "org.xmind.ui.org-chart.down"
    case timeline = "org.xmind.ui.timeline.horizontal"

    init?(xmindStructure: String?) {
        guard let xmindStructure else { return nil }
        switch xmindStructure {
        case "org.xmind.ui.timeline.horizontal.up", "org.xmind.ui.timeline.horizontal.down":
            self = .timeline
        default:
            self.init(rawValue: xmindStructure)
        }
    }

    var title: String {
        switch self {
        case .balanced: return "双向导图"
        case .right: return "向右逻辑图"
        case .left: return "向左逻辑图"
        case .down: return "向下组织图"
        case .timeline: return "时间轴"
        }
    }
}

func mapID() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
}

func newTopic(_ title: String) -> MapObject {
    ["id": mapID(), "class": "topic", "title": title]
}

func newSheet(_ title: String, root: MapObject = newTopic("中心主题")) -> MapObject {
    var root = root
    if root["structureClass"] == nil { root["structureClass"] = MapLayout.balanced.rawValue }
    return ["id": mapID(), "class": "sheet", "title": title, "rootTopic": root]
}

enum TopicLink {
    static func webURL(_ raw: String) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let hasScheme = URLComponents(string: value)?.scheme != nil
        guard let url = URL(string: hasScheme ? value : "https://" + value),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let host = url.host, !host.isEmpty,
              hasScheme || host.contains(".") || host == "localhost" else { return nil }
        return url
    }

    static func canOpen(_ link: String) -> Bool {
        if link.hasPrefix("xmind:#") { return link.count > 7 }
        guard let url = URL(string: link) else { return false }
        if url.isFileURL {
            return url.path.hasPrefix("/") && (url.host == nil || url.host == "" || url.host == "localhost")
        }
        return ["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host != nil
    }
}

extension Dictionary where Key == String, Value == Any {
    var id: String { self["id"] as? String ?? "" }
    var title: String { self["title"] as? String ?? "" }
    var displayTitle: String { title.isEmpty ? "未命名主题" : title }
    var root: MapObject { self["rootTopic"] as? MapObject ?? [:] }
    var relationships: [MapObject] { self["relationships"] as? [MapObject] ?? [] }
    var groupedChildren: [String: Any] { self["children"] as? [String: Any] ?? [:] }
    var labels: [String] { self["labels"] as? [String] ?? [] }
    var link: String { self["href"] as? String ?? "" }
    var isFolded: Bool { self["branch"] as? String == "folded" }
    var mapLayout: MapLayout { MapLayout(xmindStructure: self["structureClass"] as? String) ?? .balanced }

    var rightTopicCount: Int {
        let count = children().count
        return Swift.min(count, Swift.max(0, self["mozhiRightTopicCount"] as? Int ?? (count + 1) / 2))
    }

    var nextRootSide: Workbook.RootSide {
        rightTopicCount <= children().count - rightTopicCount ? .right : .left
    }

    var noteText: String {
        guard let notes = self["notes"] as? MapObject else { return "" }
        if let plain = (notes["plain"] as? MapObject)?["content"] as? String, !plain.isEmpty { return plain }
        return TopicNotes.text(in: self).string
    }

    mutating func setPlainNotes(_ text: String) {
        var notes = self["notes"] as? MapObject ?? [:]
        for key in ["html", "ops", "realHTML"] { notes.removeValue(forKey: key) }
        notes["plain"] = text.isEmpty ? nil : ["content": text]
        self["notes"] = notes.isEmpty ? nil : notes
    }

    var imagePath: String? {
        (self["image"] as? MapObject).flatMap { $0["src"] as? String }.flatMap(embeddedPath)
    }

    func imageRecord(resizedTo size: CGSize) -> MapObject? {
        guard var image = self["image"] as? MapObject,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        image["width"] = Double(size.width)
        image["height"] = Double(size.height)
        return image
    }

    var attachmentPath: String? { embeddedPath(link) }

    var markerIDs: [String] {
        (self["markers"] as? [MapObject] ?? []).compactMap { $0["markerId"] as? String }
    }

    func children(_ group: String = "attached") -> [MapObject] {
        groupedChildren[group] as? [MapObject] ?? []
    }

    mutating func setChildren(_ topics: [MapObject], group: String = "attached") {
        let previous = children(group)
        var groups = groupedChildren
        groups[group] = topics.isEmpty ? nil : topics
        if group == "attached", previous.map(\.id) != topics.map(\.id) {
            let indices = [String: Int](uniqueKeysWithValues: topics.enumerated().map { ($0.element.id, $0.offset) })
            for kind in ["boundaries", "summaries"] {
                guard let decorations = self[kind] as? [MapObject] else { continue }
                var removedSummaryIDs = Set<String>()
                let updated: [MapObject] = decorations.compactMap { decoration in
                    guard let range = decoration["range"] as? String,
                          let indicesBefore = parseBranchRange(range),
                          indicesBefore.lowerBound >= 0, indicesBefore.upperBound < previous.count else {
                        return decoration
                    }
                    let remaining = previous[indicesBefore].compactMap { indices[$0.id] }
                    guard let first = remaining.min(), let last = remaining.max() else {
                        if let summaryID = decoration["topicId"] as? String { removedSummaryIDs.insert(summaryID) }
                        return nil
                    }
                    var decoration = decoration
                    decoration["range"] = "(\(first),\(last))"
                    return decoration
                }
                self[kind] = updated.isEmpty ? nil : updated
                if let summaries = groups["summary"] as? [MapObject], !removedSummaryIDs.isEmpty {
                    let remaining = summaries.filter { !removedSummaryIDs.contains($0.id) }
                    groups["summary"] = remaining.isEmpty ? nil : remaining
                }
            }
        }
        self["children"] = groups.isEmpty ? nil : groups
    }

    mutating func setRootBranches(_ topics: [MapObject], rightCount: Int) {
        setChildren(topics)
        self["mozhiRightTopicCount"] = rightCount == (topics.count + 1) / 2 ? nil : rightCount
    }

    mutating func insertRootBranches(_ topics: [MapObject], side: Workbook.RootSide) {
        var branches = children()
        let split = rightTopicCount
        branches.insert(contentsOf: side == .left ? Array(topics.reversed()) : topics, at: split)
        setRootBranches(branches, rightCount: split + (side == .right ? topics.count : 0))
    }
}

func parseBranchRange(_ input: String) -> ClosedRange<Int>? {
    let pieces = input.trimmingCharacters(in: CharacterSet(charactersIn: "()")).split(separator: ",")
    guard pieces.count == 2,
          let start = Int(pieces[0].trimmingCharacters(in: .whitespaces)),
          let end = Int(pieces[1].trimmingCharacters(in: .whitespaces)), start <= end else { return nil }
    return start...end
}

struct TopicStep {
    let group: String
    let index: Int
}

struct Workbook {
    private static let visibleGroups = ["attached", "detached", "summary"]
    var sheets: [MapObject]
    var embeddedAssets: [String: EmbeddedAsset] = [:]

    init(sheets: [MapObject] = [newSheet("画布 1")]) { self.sheets = sheets }

    func referencedAssets() -> Set<String> {
        var paths = Set<String>()
        var pending = sheets.map(\.root)
        while let topic = pending.popLast() {
            for path in [topic.imagePath, topic.attachmentPath].compactMap({ $0 }) {
                paths.insert(path)
                if let decoded = path.removingPercentEncoding { paths.insert(decoded) }
            }
            for group in Self.visibleGroups { pending.append(contentsOf: topic.children(group)) }
        }
        return paths
    }

    static func validated(_ sheets: [MapObject]) throws -> Workbook {
        guard !sheets.isEmpty else { throw MapFileError.invalidWorkbook }
        var sheetIDs = Set<String>()
        for sheet in sheets {
            guard !sheet.id.isEmpty, sheetIDs.insert(sheet.id).inserted, !sheet.root.id.isEmpty else {
                throw MapFileError.invalidWorkbook
            }
            var ids = Set<String>()
            var pending = [(sheet.root, 0)]
            while let (topic, depth) = pending.popLast() {
                guard depth < 192, ids.count < 120_000 else { throw MapFileError.oversized }
                guard !topic.id.isEmpty, ids.insert(topic.id).inserted else { throw MapFileError.invalidWorkbook }
                for group in visibleGroups {
                    if let value = topic.groupedChildren[group], !(value is [MapObject]) {
                        throw MapFileError.invalidWorkbook
                    }
                    pending.append(contentsOf: topic.children(group).map { ($0, depth + 1) })
                }
            }
        }
        return Workbook(sheets: sheets)
    }

    func path(to id: String, in sheetIndex: Int) -> [TopicStep]? {
        guard sheets.indices.contains(sheetIndex) else { return nil }
        return Self.path(to: id, from: sheets[sheetIndex].root)
    }

    private static func path(to id: String, from topic: MapObject) -> [TopicStep]? {
        if topic.id == id { return [] }
        for group in visibleGroups {
            for (index, child) in topic.children(group).enumerated() {
                if let path = path(to: id, from: child) { return [TopicStep(group: group, index: index)] + path }
            }
        }
        return nil
    }

    func topic(_ id: String, in sheetIndex: Int) -> MapObject? {
        guard let path = path(to: id, in: sheetIndex) else { return nil }
        return path.reduce(sheets[sheetIndex].root) { $0.children($1.group)[$1.index] }
    }

    func foldedAncestors(of id: String, in sheetIndex: Int) -> Set<String> {
        guard let path = path(to: id, in: sheetIndex) else { return [] }
        var folded: Set<String> = []
        var topic = sheets[sheetIndex].root
        for step in path {
            if topic.isFolded { folded.insert(topic.id) }
            topic = topic.children(step.group)[step.index]
        }
        return folded
    }

    mutating func edit(_ id: String, in sheetIndex: Int, _ update: (inout MapObject) -> Void) {
        guard let path = path(to: id, in: sheetIndex) else { return }
        updateTopic(at: path, in: sheetIndex, update)
    }

    private mutating func updateTopic(at path: [TopicStep], in sheetIndex: Int, _ update: (inout MapObject) -> Void) {
        var root = sheets[sheetIndex].root
        Self.edit(&root, path[...], update)
        sheets[sheetIndex]["rootTopic"] = root
    }

    private static func edit(_ topic: inout MapObject, _ path: ArraySlice<TopicStep>, _ update: (inout MapObject) -> Void) {
        guard let step = path.first else { update(&topic); return }
        var children = topic.children(step.group)
        edit(&children[step.index], path.dropFirst(), update)
        topic.setChildren(children, group: step.group)
    }

    mutating func setLink(_ href: String, on id: String, in index: Int) -> Bool {
        guard let path = path(to: id, in: index) else { return false }
        let previous = path.reduce(sheets[index].root) { $0.children($1.group)[$1.index] }
        guard href != previous.link, previous.attachmentPath == nil || path.count < 191 else { return false }
        updateTopic(at: path, in: index) { current in
            // An XMind topic has a single href slot. Keep the embedded file reachable when that slot becomes a link.
            if let attachment = current.attachmentPath {
                var file = newTopic((attachment as NSString).lastPathComponent)
                file["href"] = current.link
                current.setChildren(current.children() + [file])
            }
            current["href"] = href.isEmpty ? nil : href
        }
        return true
    }

    mutating func insert(_ topics: [MapObject], after selection: String, in sheetIndex: Int, sibling: Bool) {
        guard let path = path(to: selection, in: sheetIndex) else { return }
        if sibling, let last = path.last, last.group != "summary" {
            updateTopic(at: Array(path.dropLast()), in: sheetIndex) { parent in
                var list = parent.children(last.group)
                if path.count == 1 && last.group == "attached" && parent.mapLayout == .balanced {
                    let split = parent.rightTopicCount
                    let right = last.index < split
                    let ordered = right ? topics : Array(topics.reversed())
                    list.insert(contentsOf: ordered, at: right ? last.index + 1 : last.index)
                    parent.setRootBranches(list, rightCount: split + (right ? topics.count : 0))
                } else {
                    list.insert(contentsOf: topics, at: last.index + 1)
                    parent.setChildren(list, group: last.group)
                }
            }
        } else if path.count < 191 {
            updateTopic(at: path, in: sheetIndex) { parent in
                parent.removeValue(forKey: "branch")
                if path.isEmpty && parent.mapLayout == .balanced {
                    parent.insertRootBranches(topics, side: parent.nextRootSide)
                } else {
                    parent.setChildren(parent.children() + topics)
                }
            }
        }
    }

    @discardableResult
    mutating func remove(_ id: String, in sheetIndex: Int) -> String? {
        guard let path = path(to: id, in: sheetIndex), let last = path.last,
              let removed = topic(id, in: sheetIndex) else { return nil }
        var parentID = ""
        updateTopic(at: Array(path.dropLast()), in: sheetIndex) { parent in
            parentID = parent.id
            Self.detachChild(last, from: &parent, atRoot: path.count == 1)
            if last.group == "summary" {
                let records = (parent["summaries"] as? [MapObject] ?? []).filter { ($0["topicId"] as? String) != id }
                parent["summaries"] = records.isEmpty ? nil : records
            }
        }
        var ids = Set([id])
        var descendants = [removed]
        while let topic = descendants.popLast() {
            ids.insert(topic.id)
            descendants.append(contentsOf: Self.visibleGroups.flatMap { topic.children($0) })
        }
        let relationships = sheets[sheetIndex].relationships.filter {
            !ids.contains($0["end1Id"] as? String ?? "") && !ids.contains($0["end2Id"] as? String ?? "")
        }
        sheets[sheetIndex]["relationships"] = relationships.isEmpty ? nil : relationships
        return parentID
    }

    struct AnnotationSpan {
        let parentID: String
        let indices: ClosedRange<Int>

        var range: String { "(\(indices.lowerBound),\(indices.upperBound))" }
    }

    func annotationSpan(for selection: Set<String>, in sheetIndex: Int) -> AnnotationSpan? {
        guard !selection.isEmpty, sheets.indices.contains(sheetIndex), !selection.contains(sheets[sheetIndex].root.id) else {
            return nil
        }
        var topics = [(parent: String, index: Int)]()
        var incompatible = false
        func scan(_ parent: MapObject) {
            for group in Self.visibleGroups {
                for (index, child) in parent.children(group).enumerated() {
                    if selection.contains(child.id) {
                        if group == "attached" { topics.append((parent.id, index)) }
                        else { incompatible = true }
                    } else {
                        scan(child)
                    }
                }
            }
        }
        scan(sheets[sheetIndex].root)
        guard !incompatible, let first = topics.first, topics.allSatisfy({ $0.parent == first.parent }),
              let low = topics.map(\.index).min(), let high = topics.map(\.index).max(),
              high - low + 1 == topics.count else { return nil }
        return AnnotationSpan(parentID: first.parent, indices: low...high)
    }

    mutating func addSummary(_ span: AnnotationSpan, in sheetIndex: Int) -> String {
        let topic = newTopic("概要")
        let summary: MapObject = ["id": mapID(), "class": "summary", "range": span.range, "topicId": topic.id]
        edit(span.parentID, in: sheetIndex) { parent in
            parent.setChildren(parent.children("summary") + [topic], group: "summary")
            parent["summaries"] = (parent["summaries"] as? [MapObject] ?? []) + [summary]
        }
        return topic.id
    }

    mutating func addBoundary(_ span: AnnotationSpan, in sheetIndex: Int) -> String {
        let id = mapID()
        let record: MapObject = ["id": id, "class": "boundary", "range": span.range, "title": ""]
        edit(span.parentID, in: sheetIndex) { parent in
            parent["boundaries"] = (parent["boundaries"] as? [MapObject] ?? []) + [record]
        }
        return id
    }

    enum DropPlacement: Hashable { case inside, before, after }
    enum RootSide: Hashable { case left, right }

    func canMove(_ id: String, to target: String, placement: DropPlacement, in sheetIndex: Int) -> Bool {
        guard id != target, let moving = topic(id, in: sheetIndex), let fromPath = path(to: id, in: sheetIndex),
              let last = fromPath.last, last.group != "summary",
              let destination = path(to: target, in: sheetIndex),
              Self.path(to: target, from: moving) == nil else { return false }
        if placement != .inside, destination.last?.group != "attached" { return false }
        let parentDepth = placement == .inside ? destination.count : destination.count - 1
        return parentDepth + 1 + Self.depth(of: moving) < 192
    }

    private static func depth(of topic: MapObject) -> Int {
        visibleGroups.flatMap { topic.children($0) }.map { depth(of: $0) + 1 }.max() ?? 0
    }

    mutating func move(_ id: String, to target: String, placement: DropPlacement, in sheetIndex: Int,
                       rootSide: RootSide? = nil) -> Bool {
        guard canMove(id, to: target, placement: placement, in: sheetIndex),
              var moving = topic(id, in: sheetIndex), let fromPath = path(to: id, in: sheetIndex),
              let last = fromPath.last, let destinationPath = path(to: target, in: sheetIndex) else { return false }
        moving.removeValue(forKey: "position")
        let fromParent = Array(fromPath.dropLast())
        if placement == .inside, fromParent.isEmpty, destinationPath.isEmpty, last.group == "attached",
           let rootSide, sheets[sheetIndex].root.mapLayout == .balanced {
            let root = sheets[sheetIndex].root
            let current = last.index < root.rightTopicCount ? RootSide.right : .left
            guard current != rootSide else { return false }
            updateTopic(at: [], in: sheetIndex) { parent in
                var branches = parent.children()
                branches.remove(at: last.index)
                let split = parent.rightTopicCount - (current == .right ? 1 : 0)
                branches.insert(moving, at: split)
                parent.setRootBranches(branches, rightCount: split + (rootSide == .right ? 1 : 0))
            }
            return true
        }
        if placement != .inside, last.group == "attached", let destinationStep = destinationPath.last,
           fromParent.map(\.index) == destinationPath.dropLast().map(\.index),
           fromParent.map(\.group) == destinationPath.dropLast().map(\.group) {
            var changed = false
            updateTopic(at: fromParent, in: sheetIndex) { parent in
                var siblings = parent.children()
                let split = parent.rightTopicCount
                let balancedRoot = fromParent.isEmpty && parent.mapLayout == .balanced
                let fromRight = last.index < split
                let toRight = destinationStep.index < split
                siblings.remove(at: last.index)
                var index = destinationStep.index - (last.index < destinationStep.index ? 1 : 0)
                if (placement == .after) != (balancedRoot && !toRight) { index += 1 }
                let newSplit = split - (fromRight ? 1 : 0) + (toRight ? 1 : 0)
                guard index != last.index || (balancedRoot && newSplit != split) else { return }
                siblings.insert(moving, at: index)
                if balancedRoot { parent.setRootBranches(siblings, rightCount: newSplit) }
                else { parent.setChildren(siblings) }
                changed = true
            }
            return changed
        }
        updateTopic(at: fromParent, in: sheetIndex) { parent in
            Self.detachChild(last, from: &parent, atRoot: fromParent.isEmpty)
        }
        guard let targetPath = path(to: target, in: sheetIndex) else { return false }
        if placement == .inside {
            updateTopic(at: targetPath, in: sheetIndex) { parent in
                parent.removeValue(forKey: "branch")
                if targetPath.isEmpty && parent.mapLayout == .balanced {
                    parent.insertRootBranches([moving], side: rootSide ?? parent.nextRootSide)
                } else {
                    parent.setChildren(parent.children() + [moving])
                }
            }
        } else if let step = targetPath.last {
            updateTopic(at: Array(targetPath.dropLast()), in: sheetIndex) { parent in
                var siblings = parent.children()
                if targetPath.count == 1 && parent.mapLayout == .balanced {
                    let split = parent.rightTopicCount
                    let right = step.index < split
                    let after = (placement == .after) == right
                    siblings.insert(moving, at: step.index + (after ? 1 : 0))
                    parent.setRootBranches(siblings, rightCount: split + (right ? 1 : 0))
                } else {
                    siblings.insert(moving, at: step.index + (placement == .after ? 1 : 0))
                    parent.setChildren(siblings)
                }
            }
        }
        return true
    }

    func canFloat(_ id: String, in sheetIndex: Int) -> Bool {
        guard let path = path(to: id, in: sheetIndex), let last = path.last else { return false }
        return last.group != "summary"
    }

    mutating func moveToCanvas(_ id: String, x: Double, y: Double, in sheetIndex: Int) -> Bool {
        guard x.isFinite, y.isFinite, abs(x) < 100_000, abs(y) < 100_000,
              let path = path(to: id, in: sheetIndex), let last = path.last, last.group != "summary",
              var moving = topic(id, in: sheetIndex) else { return false }
        let position = ["x": x, "y": y]
        if path.count == 1 && last.group == "detached" {
            guard (moving["position"] as? [String: Double]) != position else { return false }
            edit(id, in: sheetIndex) { $0["position"] = position }
        } else {
            moving["position"] = position
            updateTopic(at: Array(path.dropLast()), in: sheetIndex) {
                Self.detachChild(last, from: &$0, atRoot: path.count == 1)
            }
            updateTopic(at: [], in: sheetIndex) { $0.setChildren($0.children("detached") + [moving], group: "detached") }
        }
        return true
    }

    private static func detachChild(_ step: TopicStep, from parent: inout MapObject, atRoot: Bool) {
        var list = parent.children(step.group)
        list.remove(at: step.index)
        if atRoot && step.group == "attached" && parent.mapLayout == .balanced {
            let split = parent.rightTopicCount
            parent.setRootBranches(list, rightCount: split - (step.index < split ? 1 : 0))
        } else {
            parent.setChildren(list, group: step.group)
        }
    }

    mutating func reveal(_ id: String, in sheetIndex: Int) {
        guard let path = path(to: id, in: sheetIndex), !path.isEmpty else { return }
        for length in 0..<path.count {
            updateTopic(at: Array(path.prefix(length)), in: sheetIndex) { $0.removeValue(forKey: "branch") }
        }
    }

    func markdown() -> String {
        sheets.map { sheet in
            let header = sheet.title.isEmpty ? "未命名画布" : Self.markdownText(sheet.title)
            return "# \(header)\n\n" + Self.markdown(sheet.root, depth: 0).joined(separator: "\n")
        }.joined(separator: "\n\n---\n\n") + "\n"
    }

    static func outlineText(_ topic: MapObject, depth: Int = 0) -> String {
        ([String(repeating: "\t", count: depth) + inline(topic.displayTitle)]
         + visibleGroups.flatMap { group in topic.children(group).map { outlineText($0, depth: depth + 1) } })
            .joined(separator: "\n")
    }

    static func pasteTopics(_ text: String, maxDepth: Int) -> [MapObject] {
        let lines = text.components(separatedBy: .newlines)
        var rows: [(Int, String)] = []
        var base: Int?
        for line in lines.prefix(10_000) {
            let whitespace = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
            var title = line.trimmingCharacters(in: .whitespaces)
            if title.hasPrefix("- ") || title.hasPrefix("* ") { title = String(title.dropFirst(2)) }
            guard !title.isEmpty else { continue }
            if base == nil { base = whitespace }
            let depth = min(maxDepth, max(0, (whitespace - (base ?? 0)) / 2))
            rows.append((depth, String(title.prefix(4_000))))
        }
        var index = 0
        func read(level: Int) -> [MapObject] {
            var topics: [MapObject] = []
            while index < rows.count, rows[index].0 >= level {
                let (depth, title) = rows[index]
                index += 1
                var topic = newTopic(title)
                if index < rows.count, rows[index].0 > depth {
                    topic.setChildren(read(level: rows[index].0))
                }
                topics.append(topic)
            }
            return topics
        }
        return read(level: 0)
    }

    private static func markdownText(_ value: String) -> String {
        let line = value.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
        let escaped = line.replacingOccurrences(of: #"([\\\x60*_\[\]<>#~|])"#, with: #"\\$1"#, options: .regularExpression)
        return escaped.replacingOccurrences(of: #"^(\s*(?:[0-9]{1,9})?)([+.)-])(?=\s|$)"#, with: #"$1\\$2"#, options: .regularExpression)
    }

    private static func markdown(_ topic: MapObject, depth: Int) -> [String] {
        let indent = String(repeating: "  ", count: depth)
        var title = markdownText(topic.displayTitle)
        if !topic.link.isEmpty, let url = URL(string: topic.link), url.host != nil, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            title = "[\(title)](<\(url.absoluteString)>)"
        }
        if !topic.labels.isEmpty { title += " · " + topic.labels.map(markdownText).joined(separator: "、") }
        var lines = [indent + "- " + title]
        let note = topic.noteText.trimmingCharacters(in: .newlines)
        if !note.isEmpty {
            lines += note.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
                indent + "  >" + ($0.isEmpty ? "" : " " + String($0))
            }
        }
        lines += visibleGroups.flatMap { group in topic.children(group).flatMap { markdown($0, depth: depth + 1) } }
        return lines
    }

    private static func inline(_ value: String) -> String {
        value.components(separatedBy: .newlines).joined(separator: " ")
    }

    static var example: Workbook {
        func branch(_ name: String, _ leaves: [String], note: String = "") -> MapObject {
            var topic = newTopic(name)
            topic.setChildren(leaves.map(newTopic))
            if !note.isEmpty { topic["notes"] = ["plain": ["content": note]] }
            return topic
        }
        var root = newTopic("新品上市")
        root.setChildren([
            branch("用户与场景", ["谁最先买", "什么时候需要", "现有方案的痛点"]),
            branch("商品方案", ["核心卖点", "规格与价格", "首批备货"], note: "先确定一个主推规格，再安排小批量试卖。"),
            branch("上市节奏", ["准备素材", "小范围测试", "正式上架"]),
            branch("复盘指标", ["访客与转化", "退款与反馈", "补货判断"])
        ])
        return Workbook(sheets: [newSheet("上市计划", root: root), newSheet("会上待定")])
    }
}
