import AppKit

extension NSColor {
    static func mapHex(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

enum MapColors {
    private static func adaptive(_ lightHex: UInt32, _ darkHex: UInt32) -> NSColor {
        let light = NSColor.mapHex(lightHex), dark = NSColor.mapHex(darkHex)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    static let ink = adaptive(0x20362D, 0xE3EEE6)
    static let secondary = adaptive(0x59695F, 0xA7B9AD)
    static let accent = adaptive(0x23694F, 0x79C5A5)
    static let primaryButton = adaptive(0x23694F, 0x267259)
    static let root = adaptive(0x244A3C, 0x25513F)
    static let chrome = adaptive(0xFBFBF8, 0x202925)
    static let sidebar = adaptive(0xF4F6F1, 0x242D28)
    static let paper = adaptive(0xFCFBF6, 0x18201C)
    static let line = adaptive(0xDCE2D9, 0x394941)
    static let selected = adaptive(0xDDECE1, 0x30483D)
    static let dot = adaptive(0xDFE4D8, 0x34443A)
    static let node = adaptive(0xFFFFFC, 0x2A352D)
    static let control = adaptive(0xFFFFFF, 0x28352E)
    static let rootDetail = adaptive(0xD1EBDD, 0xC8E5D8)
    static let relationship = adaptive(0x795A71, 0xD1A7C6)
    static let branch = [
        adaptive(0x548570, 0x79B79D), adaptive(0x587DA0, 0x83AFCF), adaptive(0xAC7A37, 0xD7B271),
        adaptive(0x8D719C, 0xBBA0CC), adaptive(0xA56458, 0xD79C90), adaptive(0x738449, 0xADC083)
    ]
    static let tint = [
        adaptive(0xE7F1EA, 0x2C4238), adaptive(0xE8EFF6, 0x2B3E49), adaptive(0xF6EFDE, 0x443A2B),
        adaptive(0xF1E9F3, 0x403546), adaptive(0xF7EBE6, 0x45362F), adaptive(0xEEF1E1, 0x38412D)
    ]
}

struct MapScene {
    static let maximumImageDimension: CGFloat = 100_000
    private static let imageGap: CGFloat = 7

    enum Direction {
        case right, left, down, up
        var isVertical: Bool { self == .down || self == .up }
    }

    // Multiline topics use the same TextKit layout as the native field editor.
    final class WrappedTitle {
        private let storage: NSTextStorage
        private let manager = NSLayoutManager()
        private let container: NSTextContainer
        let height: CGFloat

        init(_ text: NSAttributedString, width: CGFloat) {
            storage = NSTextStorage(attributedString: text)
            container = NSTextContainer(size: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            storage.addLayoutManager(manager)
            manager.addTextContainer(container)
            manager.ensureLayout(for: container)
            height = max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)
        }

        func draw(in rect: CGRect) {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: rect).addClip()
            manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container),
                               at: CGPoint(x: rect.midX - container.size.width / 2, y: rect.minY))
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    struct LabelLayout {
        static let font = NSFont.systemFont(ofSize: 10, weight: .medium)
        var chips: [(name: String, frame: CGRect)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0

        init(_ labels: [String], maxWidth: CGFloat) {
            var x: CGFloat = 0, y: CGFloat = 3
            for name in labels where !name.isEmpty {
                let w = min(maxWidth, 12 + ceil((name as NSString).size(withAttributes: [.font: Self.font]).width))
                if x > 0, x + w > maxWidth { x = 0; y += 18 }
                let frame = CGRect(x: x, y: y, width: w, height: 15)
                chips.append((name, frame))
                width = max(width, frame.maxX)
                height = frame.maxY
                x = frame.maxX + 4
            }
        }
    }

    struct Node {
        let topic: MapObject
        let parent: String?
        let rect: CGRect
        let depth: Int
        let color: Int
        let direction: Direction
        let folded: Bool
        let titleHeight: CGFloat
        let displayText: NSAttributedString
        let wrappedTitle: WrappedTitle?
        let image: NSImage?
        let imageSize: CGSize
        let widthWithoutImage: CGFloat
        let labelLayout: LabelLayout

        var id: String { topic.id }
        var childCount: Int { topic.children().count + topic.children("summary").count }
        var indicatorCount: Int {
            (topic.noteText.isEmpty ? 0 : 1) + (topic.link.isEmpty ? 0 : 1) + (topic.markerIDs.isEmpty ? 0 : 1)
        }
        private var titleInset: CGFloat { depth == 0 ? 21 : 12 }
        var occupiedRect: CGRect {
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + labelLayout.height)
        }
        func chipFrame(_ local: CGRect) -> CGRect { local.offsetBy(dx: rect.minX, dy: rect.maxY) }
        var imageLayoutPadding: CGSize {
            CGSize(width: titleInset * 2 + CGFloat(indicatorCount * 15), height: rect.height - imageSize.height)
        }

        var imageRect: CGRect? {
            guard image != nil, imageSize.width > 0, imageSize.height > 0 else { return nil }
            let verticalPadding: CGFloat = depth == 0 ? 24 : 14
            let availableHeight = rect.height - verticalPadding - titleHeight - MapScene.imageGap
            let scale = min(1, (rect.width - titleInset * 2) / imageSize.width, availableHeight / imageSize.height)
            guard scale > 0 else { return nil }
            let width = imageSize.width * scale
            let height = imageSize.height * scale
            let top = rect.midY - (height + MapScene.imageGap + titleHeight) / 2
            return CGRect(x: rect.midX - width / 2, y: top, width: width, height: height)
        }

        var titleRect: CGRect {
            let top = imageRect.map { $0.maxY + MapScene.imageGap } ?? rect.midY - titleHeight / 2
            return CGRect(x: rect.minX + titleInset, y: top,
                          width: max(1, rect.width - titleInset * 2 - CGFloat(indicatorCount * 15)), height: titleHeight)
        }
        func at(_ rect: CGRect) -> Node {
            Node(topic: topic, parent: parent, rect: rect, depth: depth, color: color, direction: direction,
                 folded: folded, titleHeight: titleHeight, displayText: displayText, wrappedTitle: wrappedTitle,
                 image: image, imageSize: imageSize,
                 widthWithoutImage: widthWithoutImage, labelLayout: labelLayout)
        }
    }

    struct Edge {
        let from: String
        let to: String?
        let direction: Direction
        var startsAtStem = false

        func endpoints(from a: CGRect, to b: CGRect?) -> (start: CGPoint, end: CGPoint) {
            let start: CGPoint
            let target: CGPoint?
            let joint: CGPoint
            switch direction {
            case .right:
                start = CGPoint(x: a.maxX, y: a.midY)
                target = b.map { CGPoint(x: $0.minX, y: $0.midY) }
                joint = CGPoint(x: start.x + 34, y: start.y)
            case .left:
                start = CGPoint(x: a.minX, y: a.midY)
                target = b.map { CGPoint(x: $0.maxX, y: $0.midY) }
                joint = CGPoint(x: start.x - 34, y: start.y)
            case .down:
                start = CGPoint(x: a.midX, y: a.maxY)
                target = b.map { CGPoint(x: $0.midX, y: $0.minY) }
                joint = CGPoint(x: start.x, y: start.y + 34)
            case .up:
                start = CGPoint(x: a.midX, y: a.minY)
                target = b.map { CGPoint(x: $0.midX, y: $0.maxY) }
                joint = CGPoint(x: start.x, y: start.y - 34)
            }
            return (startsAtStem ? joint : start, target ?? joint)
        }
    }

    struct Boundary {
        static let padding: CGFloat = 12
        static let labelInset: CGFloat = 7
        static let labelOverlap: CGFloat = 1

        let selection: CanvasAnnotation
        let rect: CGRect
        let title: String
        let color: Int
        let label: AnnotationLabel

        init(selection: CanvasAnnotation, rect: CGRect, title: String, color: Int) {
            self.selection = selection
            self.rect = rect
            self.title = title
            self.color = color
            label = AnnotationLabel(title)
        }

        var titleAnchor: CGPoint { CGPoint(x: rect.minX + Self.labelInset, y: rect.minY + Self.labelOverlap) }
        var titleRect: CGRect {
            label.frame(at: titleAnchor, centered: false)
        }
    }

    struct SummaryBracket {
        let area: CGRect
        let ownerID: String
        let topicID: String
        let direction: Direction
        let color: Int

        func connector(to target: CGRect) -> (start: CGPoint, end: CGPoint) {
            switch direction {
            case .down:
                return (CGPoint(x: target.midX, y: area.maxY + 22), CGPoint(x: target.midX, y: target.minY))
            case .up:
                return (CGPoint(x: target.midX, y: area.minY - 22), CGPoint(x: target.midX, y: target.maxY))
            case .right:
                return (CGPoint(x: area.maxX + 22, y: target.midY), CGPoint(x: target.minX, y: target.midY))
            case .left:
                return (CGPoint(x: area.minX - 22, y: target.midY), CGPoint(x: target.maxX, y: target.midY))
            }
        }
    }

    enum FoldAnchor {
        case branch(Edge)
        case summary(SummaryBracket)
    }

    private(set) var nodes: [Node] = []
    private(set) var byID: [String: Node] = [:]
    private(set) var edges: [Edge] = []
    private(set) var foldAnchors: [String: FoldAnchor] = [:]
    private(set) var boundaries: [Boundary] = []
    private(set) var summaryBrackets: [SummaryBracket] = []
    private(set) var bounds: CGRect = .null
    private(set) var relationships: [MapObject] = []
    private var topicBounds: CGRect = .null
    let rootID: String
    let layout: MapLayout
    private let branchColors: [String: Int]
    private typealias MakeMetric = (MapObject, Int, Bool) -> Metric
    private typealias IndexedBranch = (index: Int, metric: Metric)
    private typealias PlacedBranch = (index: Int, metric: Metric, offset: CGFloat)

    init(sheet: MapObject, expanded: Set<String>, branchColors: [String: Int] = [:], image: (String) -> NSImage?) {
        self.init(sheet: sheet, expanded: expanded, branchColors: branchColors) {
            Metric($0, depth: $1, folded: $2, image: image)
        }
    }

    func resizingTitle(of id: String, to title: String, in sheet: MapObject,
                       expanded: Set<String>, image: (String) -> NSImage?) -> MapScene? {
        guard let node = byID[id], node.topic.title != title else { return nil }
        var topic = node.topic
        topic["title"] = title
        let draft = Metric(topic, depth: node.depth, folded: node.folded, image: image)
        guard draft.size != node.occupiedRect.size || draft.titleHeight != node.titleHeight else { return nil }
        return relayout(with: draft, in: sheet, expanded: expanded, image: image)
    }

    func resizingImage(of id: String, to size: CGSize, in sheet: MapObject,
                       expanded: Set<String>, image: (String) -> NSImage?) -> MapScene? {
        guard let node = byID[id], let record = node.topic.imageRecord(resizedTo: size) else { return nil }
        var topic = node.topic
        topic["image"] = record
        let draft = Metric(topic, depth: node.depth, folded: node.folded, image: image)
        return relayout(with: draft, in: sheet, expanded: expanded, image: image)
    }

    private func relayout(with draft: Metric, in sheet: MapObject, expanded: Set<String>,
                          image: (String) -> NSImage?) -> MapScene {
        MapScene(sheet: sheet, expanded: expanded, branchColors: branchColors) { topic, depth, folded in
            if topic.id == draft.id { return draft }
            return Metric(topic, depth: depth, folded: folded, image: image, measured: byID[topic.id])
        }
    }

    private init(sheet: MapObject, expanded: Set<String>, branchColors: [String: Int], makeMetric: MakeMetric) {
        let root = sheet.root
        rootID = root.id
        layout = root.mapLayout
        self.branchColors = branchColors
        guard !root.id.isEmpty else { return }
        let vertical = layout == .down
        let rootMetric = makeMetric(root, 0, root.isFolded && !expanded.contains(root.id))
        let rootDirection: Direction = vertical ? .down : (layout == .left ? .left : .right)
        put(rootMetric, center: .zero, parent: nil, color: 0, direction: rootDirection)
        if !root.isFolded || expanded.contains(root.id) {
            let attached = root.children()
            let children: [IndexedBranch] = attached.enumerated().map { (index, topic) in
                (index, measure(topic, depth: 1, vertical: vertical || layout == .timeline, expanded: expanded,
                                makeMetric: makeMetric))
            }
            switch layout {
            case .balanced:
                let split = root.rightTopicCount
                placeRootBranches(Array(children.prefix(split)), parent: root, direction: .right)
                placeRootBranches(Array(children.suffix(from: split).reversed()), parent: root, direction: .left)
            case .right: placeRootBranches(children, parent: root, direction: .right)
            case .left: placeRootBranches(children, parent: root, direction: .left)
            case .down: placeRootBranches(children, parent: root, direction: .down)
            case .timeline: placeTimeline(children, root: root)
            }
        }
        for detach in root.children("detached") {
            let metric = measure(detach, depth: 1, vertical: false, expanded: expanded, makeMetric: makeMetric)
            let position = detach["position"] as? MapObject
            var center = CGPoint(x: bounds.midX, y: bounds.maxY + metric.span / 2 + 70)
            if let x = (position?["x"] as? NSNumber)?.doubleValue, let y = (position?["y"] as? NSNumber)?.doubleValue,
               x.isFinite, y.isFinite, abs(x) < 100_000, abs(y) < 100_000 {
                center = CGPoint(x: x + metric.size.width / 2, y: y + metric.size.height / 2)
            }
            plot(metric, center: center, parent: nil, direction: .right,
                 color: branchColors[detach.id] ?? nodes.count % MapColors.branch.count)
        }
        let branchAreas = subtreeAreas()
        for node in nodes where !node.folded && !node.topic.children("summary").isEmpty {
            placeSummaries(of: node.topic, depth: node.depth + 1, expanded: expanded,
                           color: node.color, direction: node.direction, branchAreas: branchAreas, makeMetric: makeMetric)
        }
        collectBoundaries(using: subtreeAreas())
        topicBounds = bounds
        replaceRelationships(sheet.relationships)
    }

    mutating func replaceRelationships(_ newRelationships: [MapObject]) {
        relationships = newRelationships
        bounds = topicBounds
        for relation in relationships {
            guard let from = byID[relation["end1Id"] as? String ?? ""],
                  let to = byID[relation["end2Id"] as? String ?? ""] else { continue }
            let curve = RelationshipCurve(record: relation, from: from, to: to)
            bounds = bounds.union(curve.path.bounds.insetBy(dx: -8, dy: -18))
            if !relation.title.isEmpty {
                bounds = bounds.union(AnnotationLabel(relation.title).frame(at: curve.point(at: 0.5), centered: true))
            }
        }
    }

    private final class Metric {
        let topic: MapObject
        let depth: Int
        let size: CGSize
        let titleHeight: CGFloat
        let displayText: NSAttributedString
        let wrappedTitle: WrappedTitle?
        let folded: Bool
        let image: NSImage?
        let imageSize: CGSize
        let widthWithoutImage: CGFloat
        let labelLayout: LabelLayout
        var children: [PlacedBranch] = []
        var span: CGFloat = 0

        var id: String { topic.id }

        init(_ topic: MapObject, depth: Int, folded: Bool, image: (String) -> NSImage?, measured: Node? = nil) {
            self.topic = topic
            self.depth = depth
            self.folded = folded
            if let measured {
                size = measured.occupiedRect.size
                labelLayout = measured.labelLayout
                titleHeight = measured.titleHeight
                displayText = measured.displayText
                wrappedTitle = measured.wrappedTitle
                self.image = measured.image
                imageSize = measured.imageSize
                widthWithoutImage = measured.widthWithoutImage
                return
            }
            let font = NSFont.systemFont(ofSize: depth == 0 ? 23 : (depth == 1 ? 15 : 13.5),
                                         weight: depth < 2 ? .semibold : .medium)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            // AppKit can substitute a CJK font with a shorter line box when measuring offscreen.
            // Reserve the system font's full line height in both the canvas and its field editor.
            paragraph.minimumLineHeight = ceil(font.ascender) + ceil(-font.descender) + ceil(font.leading)
            paragraph.lineSpacing = 1
            paragraph.alignment = .center
            let style: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: depth == 0 ? NSColor.white : MapColors.ink,
                .paragraphStyle: paragraph
            ]
            displayText = NSAttributedString(string: topic.displayTitle, attributes: style)
            let maxWidth: CGFloat = depth == 0 ? 260 : 206
            let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            let natural = displayText.boundingRect(with: unbounded, options: options)
            labelLayout = LabelLayout(topic.labels, maxWidth: maxWidth)
            let flags = (topic.noteText.isEmpty ? 0 : 1) + (topic.link.isEmpty ? 0 : 1) + (topic.markerIDs.isEmpty ? 0 : 1)
            let image = topic.imagePath.flatMap(image)
            self.image = image
            if let image, image.size.width > 0, image.size.height > 0 {
                let record = topic["image"] as? MapObject
                let width = (record?["width"] as? NSNumber)?.doubleValue ?? 0
                let height = (record?["height"] as? NSNumber)?.doubleValue ?? 0
                let hasDimensions = width.isFinite && height.isFinite && width > 0 && height > 0
                let limit = MapScene.maximumImageDimension
                let box = hasDimensions ? CGSize(width: min(width, limit), height: min(height, limit)) : CGSize(width: 126, height: 61)
                let fit = min(box.width / image.size.width, box.height / image.size.height)
                imageSize = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            } else {
                imageSize = .zero
            }
            let minimumWidth: CGFloat = depth == 0 ? 154 : (depth == 1 ? 104 : 80)
            let inset: CGFloat = (depth == 0 ? 42 : 24) + CGFloat(flags * 15)
            let minimumHeight: CGFloat = depth == 0 ? 60 : (depth == 1 ? 38 : 32)
            widthWithoutImage = max(minimumWidth, min(ceil(natural.width), maxWidth) + inset, labelLayout.width)
            let width = max(widthWithoutImage, imageSize.width + inset)
            let titleWidth = width - inset
            let wraps = natural.width > titleWidth || displayText.string.rangeOfCharacter(from: .newlines) != nil
            wrappedTitle = wraps ? WrappedTitle(displayText, width: titleWidth) : nil
            titleHeight = max(17, ceil(wrappedTitle?.height ?? natural.height))
            size = CGSize(width: width,
                          height: max(minimumHeight, titleHeight + (depth == 0 ? 24 : 14))
                            + labelLayout.height + (image == nil ? 0 : imageSize.height + MapScene.imageGap))
        }
    }

    private func measure(_ topic: MapObject, depth: Int, vertical: Bool, expanded: Set<String>,
                         makeMetric: MakeMetric) -> Metric {
        let folded = topic.isFolded && !expanded.contains(topic.id)
        let metric = makeMetric(topic, depth, folded)
        metric.span = vertical ? metric.size.width : metric.size.height
        if !folded {
            let branches: [IndexedBranch] = topic.children().enumerated().map { index, child in
                (index, measure(child, depth: depth + 1, vertical: vertical, expanded: expanded, makeMetric: makeMetric))
            }
            let row = arrange(branches, parent: topic, vertical: vertical, gap: vertical ? 20 : 12)
            metric.children = row.branches
            metric.span = max(metric.span, row.span)
        }
        return metric
    }

    private func boundaryRanges(of topic: MapObject) -> [(range: ClosedRange<Int>, record: MapObject)] {
        guard let records = topic["boundaries"] as? [MapObject] else { return [] }
        let count = topic.children().count
        return records.compactMap { record in
            guard let range = (record["range"] as? String).flatMap(parseBranchRange),
                  range.lowerBound >= 0, range.upperBound < count else { return nil }
            return (range, record)
        }
    }

    private func arrange(_ branches: [IndexedBranch], parent: MapObject, vertical: Bool,
                         gap: CGFloat) -> (span: CGFloat, branches: [PlacedBranch]) {
        guard let first = branches.first?.index, let last = branches.last?.index else { return (0, []) }
        var span: CGFloat = 0
        var centers = branches.map { branch -> CGFloat in
            let center = span + branch.metric.span / 2
            span += branch.metric.span + gap
            return center
        }
        span -= gap

        let boundaries = boundaryRanges(of: parent)
        if !boundaries.isEmpty {
            var before = [CGFloat](repeating: 0, count: branches.count)
            var after = before
            for (range, record) in boundaries {
                let low = max(range.lowerBound, min(first, last))
                let high = min(range.upperBound, max(first, last))
                guard low <= high else { continue }
                // Balanced maps show the left-hand sibling range in reverse order.
                let start = first <= last ? low - first : first - high
                let end = first <= last ? high - first : first - low
                let padding = Boundary.padding
                let captionHeight = vertical ? 0 : AnnotationLabel.height - Boundary.labelOverlap
                before[start] = max(before[start], padding + captionHeight)
                var captionOverflow: CGFloat = 0
                if vertical {
                    let memberWidths = branches[start].metric.size.width + branches[end].metric.size.width
                    let frameWidth = centers[end] - centers[start] + memberWidths / 2 + 2 * padding
                    captionOverflow = max(0, Boundary.labelInset + AnnotationLabel(record.title).width - frameWidth)
                }
                after[end] = max(after[end], padding + captionOverflow)
            }
            var reserved: CGFloat = 0
            for index in branches.indices {
                reserved += before[index]
                centers[index] += reserved
                reserved += after[index]
            }
            span += reserved
        }
        let placements: [PlacedBranch] = zip(branches, centers).map { branch, center in
            (branch.index, branch.metric, center - span / 2)
        }
        return (span, placements)
    }

    func foldDirection(for node: Node) -> Direction {
        if node.depth == 0 && layout == .balanced && !node.topic.children().isEmpty && node.topic.rightTopicCount == 0 {
            return .left
        }
        return node.direction
    }

    private mutating func placeRootBranches(_ branches: [IndexedBranch], parent: MapObject, direction: Direction) {
        let vertical = direction.isVertical
        let row = arrange(branches, parent: parent, vertical: vertical, gap: vertical ? 36 : 35)
        place(row.branches, parent: parent.id, direction: direction, color: nil)
    }

    private mutating func place(_ children: [PlacedBranch], parent id: String, direction: Direction, color: Int?) {
        guard let p = byID[id] else { return }
        let sharesStem = children.count > 1
        if sharesStem {
            let stem = Edge(from: id, to: nil, direction: direction)
            edges.append(stem)
            if foldAnchors[id] == nil { foldAnchors[id] = .branch(stem) }
        }
        let axisGap = p.depth == 0 ? 75.0 : 54.0
        let center = direction.isVertical ? p.rect.midX : p.occupiedRect.midY
        for (index, child, offset) in children {
            let mid = center + offset
            let point: CGPoint
            switch direction {
            case .right: point = CGPoint(x: p.rect.maxX + axisGap + child.size.width / 2, y: mid)
            case .left: point = CGPoint(x: p.rect.minX - axisGap - child.size.width / 2, y: mid)
            case .down: point = CGPoint(x: mid, y: p.occupiedRect.maxY + axisGap + child.size.height / 2)
            case .up: point = CGPoint(x: mid, y: p.rect.minY - axisGap - child.size.height / 2)
            }
            plot(child, center: point, parent: id, direction: direction,
                 color: color ?? branchColors[child.id] ?? index % MapColors.branch.count, startsAtStem: sharesStem)
        }
    }

    private mutating func placeTimeline(_ entries: [IndexedBranch], root: MapObject) {
        guard let start = byID[root.id] else { return }
        let direction: Direction = root["structureClass"] as? String == "org.xmind.ui.timeline.horizontal.down" ? .down : .up
        let row = arrange(entries, parent: root, vertical: true, gap: 38)
        let centerX = start.rect.maxX + 42 + row.span / 2
        var predecessor = start.id
        for (index, event, offset) in row.branches {
            let center = CGPoint(x: centerX + offset, y: start.rect.midY)
            plot(event, center: center, parent: root.id, direction: direction,
                 color: branchColors[event.id] ?? index % MapColors.branch.count, axisPredecessor: predecessor)
            predecessor = event.id
        }
    }

    private mutating func plot(_ metric: Metric, center: CGPoint, parent: String?, direction: Direction, color: Int,
                               axisPredecessor: String? = nil, startsAtStem: Bool = false) {
        put(metric, center: center, parent: parent, color: color, direction: direction)
        if let parent {
            let edge = Edge(from: axisPredecessor ?? parent, to: metric.id,
                            direction: axisPredecessor == nil ? direction : .right, startsAtStem: startsAtStem)
            edges.append(edge)
            if edge.from == parent && foldAnchors[parent] == nil { foldAnchors[parent] = .branch(edge) }
        }
        if !metric.children.isEmpty {
            place(metric.children, parent: metric.id, direction: direction, color: color)
        }
    }

    private mutating func put(_ metric: Metric, center: CGPoint, parent: String?, color: Int, direction: Direction) {
        let node = Node(topic: metric.topic, parent: parent,
                        rect: CGRect(x: center.x - metric.size.width / 2, y: center.y - metric.size.height / 2,
                                     width: metric.size.width, height: metric.size.height - metric.labelLayout.height),
                        depth: metric.depth, color: color, direction: direction,
                        folded: metric.folded, titleHeight: metric.titleHeight,
                        displayText: metric.displayText, wrappedTitle: metric.wrappedTitle,
                        image: metric.image, imageSize: metric.imageSize,
                        widthWithoutImage: metric.widthWithoutImage, labelLayout: metric.labelLayout)
        nodes.append(node)
        byID[node.id] = node
        bounds = bounds.union(node.occupiedRect)
    }

    private func subtreeAreas() -> [String: CGRect] {
        var areas: [String: CGRect] = [:]
        for node in nodes.reversed() {
            let area = (areas[node.id] ?? .null).union(node.occupiedRect)
            areas[node.id] = area
            if let parent = node.parent { areas[parent] = (areas[parent] ?? .null).union(area) }
        }
        return areas
    }

    private mutating func placeSummaries(of topic: MapObject, depth: Int, expanded: Set<String>, color: Int,
                                         direction: Direction, branchAreas: [String: CGRect], makeMetric: MakeMetric) {
        guard let parent = byID[topic.id] else { return }
        let children = topic.children()
        for summary in topic.children("summary") {
            let info = (topic["summaries"] as? [MapObject])?.first { ($0["topicId"] as? String) == summary.id }
            let range = (info?["range"] as? String).flatMap(parseBranchRange)
            let members = range.flatMap { range in
                range.lowerBound >= 0 && range.upperBound < children.count ? Array(children[range]) : nil
            } ?? []
            let grouped = members.compactMap { branchAreas[$0.id] }.reduce(CGRect.null) { $0.union($1) }
            let anchor = grouped.isNull ? parent.rect : grouped
            let branch = members.first.flatMap { byID[$0.id] }
            let side = branch?.direction ?? direction
            let tone = branch?.color ?? color
            let metric = measure(summary, depth: depth, vertical: side.isVertical, expanded: expanded, makeMetric: makeMetric)
            let center: CGPoint
            let occupied = nodes.filter { node in
                side.isVertical
                    ? abs(node.rect.midX - anchor.midX) < (metric.size.width + node.rect.width) / 2 + 15
                    : abs(node.occupiedRect.midY - anchor.midY) < (metric.size.height + node.occupiedRect.height) / 2 + 15
            }
            switch side {
            case .right:
                let edge = max(anchor.maxX + 40, (occupied.map { $0.rect.maxX }.max() ?? 0) + 18)
                center = CGPoint(x: edge + metric.size.width / 2, y: anchor.midY)
            case .left:
                let edge = min(anchor.minX - 40, (occupied.map { $0.rect.minX }.min() ?? 0) - 18)
                center = CGPoint(x: edge - metric.size.width / 2, y: anchor.midY)
            case .down:
                let edge = max(anchor.maxY + 40, (occupied.map { $0.occupiedRect.maxY }.max() ?? 0) + 18)
                center = CGPoint(x: anchor.midX, y: edge + metric.size.height / 2)
            case .up:
                let edge = min(anchor.minY - 40, (occupied.map { $0.rect.minY }.min() ?? 0) - 18)
                center = CGPoint(x: anchor.midX, y: edge - metric.size.height / 2)
            }
            plot(metric, center: center, parent: nil, direction: side, color: tone)
            let bracket = SummaryBracket(area: anchor, ownerID: topic.id, topicID: summary.id, direction: side, color: tone)
            summaryBrackets.append(bracket)
            if foldAnchors[topic.id] == nil { foldAnchors[topic.id] = .summary(bracket) }
        }
    }

    private mutating func collectBoundaries(using branchAreas: [String: CGRect]) {
        for node in nodes {
            let ranges = boundaryRanges(of: node.topic)
            guard !ranges.isEmpty else { continue }
            let children = node.topic.children()
            for (range, record) in ranges {
                let grouped = children[range].compactMap { branchAreas[$0.id] }.reduce(CGRect.null) { $0.union($1) }
                guard !grouped.isNull else { continue }
                let area = grouped.insetBy(dx: -Boundary.padding, dy: -Boundary.padding)
                let selection = CanvasAnnotation.boundary(id: record.id, owner: node.id)
                let boundary = Boundary(selection: selection, rect: area, title: record.title, color: node.color)
                boundaries.append(boundary)
                bounds = bounds.union(area.insetBy(dx: 0, dy: -10))
                if !boundary.title.isEmpty { bounds = bounds.union(boundary.titleRect) }
            }
        }
    }
}
