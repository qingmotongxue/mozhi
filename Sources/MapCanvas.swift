import AppKit
import CoreText
import QuartzCore

func localFileURLs(from pasteboard: NSPasteboard) -> [URL] {
    pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
}

enum MapAction {
    case child, sibling, delete, fold, undo, redo, copy, cut, paste, relation, summary, boundary
}

protocol MapCanvasDelegate: AnyObject {
    func canvasSelected(_ id: String)
    func canvasHovered(_ id: String)
    func canvasSelectionChanged(_ ids: Set<String>, primary: String?)
    func canvasAnnotationChanged(_ annotation: CanvasAnnotation?)
    func canvasEditAnnotation(_ annotation: CanvasAnnotation)
    func canvasShapeRelationship(_ id: String, controls: RelationshipControls)
    func canvasConnect(from source: String, to target: String)
    func canvasLinkModeChanged()
    func canvasPreviewTitle(_ id: String, text: String, in scene: MapScene) -> MapScene?
    func canvasPreviewImageSize(_ id: String, size: CGSize, in scene: MapScene) -> MapScene?
    func canvasResizeImage(_ id: String, to size: CGSize)
    func canvasRename(_ id: String, to text: String)
    func canvasRenameBoundary(_ annotation: CanvasAnnotation, to text: String)
    func canvasRenameRelationship(_ id: String, to text: String)
    func canvasPerformed(_ action: MapAction)
    func canvasCanMove(_ id: String, onto target: String, placement: Workbook.DropPlacement) -> Bool
    func canvasMoved(_ id: String, onto target: String, placement: Workbook.DropPlacement, rootSide: Workbook.RootSide?)
    func canvasCanFloat(_ id: String) -> Bool
    func canvasFloated(_ id: String, to position: CGPoint)
    func canvasCreatedTopic(at position: CGPoint)
    func canvasImportFiles(_ urls: [URL], topic: String?, at position: CGPoint?)
    func canvasOpenLink(_ id: String)
    func showTopicInspector(_ kind: TopicInsert, id: String)
    func canvasDragHint(_ hint: String?)
    func canvasZoomChanged(_ zoom: CGFloat)
    func canvasMenu(for id: String) -> NSMenu
    func canvasBlankMenu(at position: CGPoint) -> NSMenu
    func canvasMenu(for annotation: CanvasAnnotation) -> NSMenu
}

private final class TopicFieldEditor: NSTextView {
    var compositionChanged: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if (event.keyCode == 36 || event.keyCode == 76), (modifiers == .shift || modifiers == .option), !hasMarkedText() {
            insertText("\n", replacementRange: selectedRange())
            return
        }
        super.keyDown(with: event)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        // AppKit does not send controlTextDidChange for provisional input.
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        compositionChanged?()
    }

    override func unmarkText() {
        super.unmarkText()
        compositionChanged?()
    }
}

private final class TopicTitleCell: NSTextFieldCell {
    // Match WrappedTitle's NSLayoutManager so each line of the draft fits the measured topic.
    let input = TopicFieldEditor(usingTextLayoutManager: false)

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        input.isFieldEditor = true
        return input
    }
}

final class MapCanvas: NSView, NSTextFieldDelegate {
    private enum DropGuide {
        case insert(TopicInsertion)
        case float(CGPoint)

        var insertion: TopicInsertion? {
            if case .insert(let value) = self { return value }
            return nil
        }
    }

    private struct DropMarker {
        let slot: CGRect
        let connector: BranchLine?
        let parentOutline: CGRect?
        var bounds: CGRect { slot.union(connector?.bounds ?? .null).union(parentOutline ?? .null) }
    }

    private struct Viewport {
        let zoom: CGFloat
        let origin: CGPoint
    }

    private struct ViewportMotion {
        let from: Viewport
        let to: Viewport
        let began: CFTimeInterval
    }

    private struct LayoutMotion {
        let beginsAt: [String: CGRect]
        let began: CFTimeInterval
    }

    private struct RightPan {
        let start: CGPoint
        let origin: CGPoint
        var moved = false
    }

    private enum BackgroundClick {
        case clear
        case annotation(CanvasAnnotation, edit: Bool)
        case newTopic
    }

    private enum PreviousClick { case blank, fold }

    private struct Marquee {
        let initial: Set<String>
        let click: BackgroundClick
        var area: CGRect? = nil
        var topics: Set<String> = []
    }

    private struct BranchLine {
        let start: CGPoint
        let end: CGPoint
        let direction: MapScene.Direction

        var center: CGPoint { CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2) }
        var bounds: CGRect {
            CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                   width: abs(start.x - end.x), height: abs(start.y - end.y))
        }
        var path: CGPath {
            let path = CGMutablePath()
            path.move(to: start)
            if direction.isVertical {
                let bend = (end.y - start.y) * 0.57
                path.addCurve(to: end, control1: CGPoint(x: start.x, y: start.y + bend),
                              control2: CGPoint(x: end.x, y: end.y - bend))
            } else {
                let bend = (end.x - start.x) * 0.55
                path.addCurve(to: end, control1: CGPoint(x: start.x + bend, y: start.y),
                              control2: CGPoint(x: end.x - bend, y: end.y))
            }
            return path
        }
        func touches(_ point: CGPoint, radius: CGFloat) -> Bool {
            bounds.insetBy(dx: -radius, dy: -radius).contains(point)
                && path.copy(strokingWithWidth: 2 * radius, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(point)
        }
    }

    private struct FoldControl: Equatable {
        let parent: String
        let center: CGPoint
        let color: Int
    }

    private enum LinkTool: Equatable {
        case off, choosingSource, connecting(String)
    }

    private enum EditTarget: Equatable {
        case topic(String)
        case annotation(CanvasAnnotation)
    }

    private struct EditingLabel {
        let frame: CGRect
        let boundaryColor: Int?
    }

    private struct LinkDraft {
        let pointer: CGPoint
        let target: String?
    }

    private enum CurvePart { case first, second, line }

    private struct CurveDrag {
        let id: String
        let part: CurvePart
        let from: CGPoint
        let original: RelationshipControls
        var preview: RelationshipControls
        let editOnClick: Bool
    }

    private enum ImageCorner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        var opposite: Self {
            switch self {
            case .topLeft: return .bottomRight
            case .topRight: return .bottomLeft
            case .bottomLeft: return .topRight
            case .bottomRight: return .topLeft
            }
        }

        func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: self == .topLeft || self == .bottomLeft ? rect.minX : rect.maxX,
                    y: self == .topLeft || self == .topRight ? rect.minY : rect.maxY)
        }

        var cursor: NSCursor {
            if #available(macOS 15.0, *) {
                let position: NSCursor.FrameResizePosition
                switch self {
                case .topLeft: position = .topLeft
                case .topRight: position = .topRight
                case .bottomLeft: position = .bottomLeft
                case .bottomRight: position = .bottomRight
                }
                return .frameResize(position: position, directions: .all)
            }
            return .crosshair
        }
    }

    private struct ImageResize {
        let id: String
        let corner: ImageCorner
        let frame: CGRect
        let anchor: CGPoint
        let viewport: Viewport
        var draftSize: CGSize?
    }

    weak var delegate: MapCanvasDelegate?
    private var committedScene: MapScene? { didSet { needsDisplay = true } }
    private var draftScene: MapScene? { didSet { needsDisplay = true } }
    var scene: MapScene? { draftScene ?? committedScene }
    var documentScene: MapScene? { committedScene }
    var selectedID = "" {
        didSet {
            setAccessibilityValue(scene?.byID[selectedID]?.topic.displayTitle ?? "")
            if oldValue != selectedID {
                clearImageSelection()
                invalidateTopic(oldValue)
                invalidateTopic(selectedID)
            }
        }
    }
    var selectedTopics: Set<String> = [] {
        didSet {
            for id in oldValue.symmetricDifference(selectedTopics) { invalidateTopic(id) }
        }
    }
    var selectedAnnotation: CanvasAnnotation? {
        didSet { if oldValue != selectedAnnotation { needsDisplay = true } }
    }
    private(set) var selectedImageID: String? {
        didSet {
            guard oldValue != selectedImageID else { return }
            if let oldValue { invalidateTopic(oldValue) }
            if let selectedImageID { invalidateTopic(selectedImageID) }
        }
    }
    var isLinking: Bool { linkTool != .off }
    var isEditing: Bool { field != nil }
    var relationStart: String? {
        if case .connecting(let source) = linkTool { return source }
        return nil
    }
    private(set) var zoom: CGFloat = 1
    private var origin = CGPoint.zero
    private var positioned = false
    private var exportMode = false
    private var tracking: NSTrackingArea?
    private var foldControl: FoldControl?
    private var foldTargets: [FoldControl] = []
    private var pressedFold: String?
    private var previousClick: PreviousClick?
    private var fileDropTopic: String? {
        didSet {
            guard oldValue != fileDropTopic else { return }
            if let oldValue { invalidateTopic(oldValue) }
            if let fileDropTopic { invalidateTopic(fileDropTopic) }
        }
    }
    #if MOZHI_VERIFY
    var visibleFoldCenter: CGPoint? { foldControl?.center }
    var visibleInsertion: TopicInsertion? { dropMarker == nil ? nil : dropGuide?.insertion }
    func displayedTopicRect(for id: String) -> CGRect? { scene?.byID[id].map(presentationRect) }
    func displayedImageFrame(for id: String) -> CGRect? {
        guard let node = scene?.byID[id] else { return nil }
        return node.at(presentationRect(node)).imageRect.map(viewport)
    }

    func indicatorFrame(_ name: String, for id: String) -> CGRect? {
        guard let node = scene?.byID[id] else { return nil }
        return topicIndicators(node.at(presentationRect(node))).first { $0.name == name }?.frame
    }

    func foldedBadgeFrame(for id: String) -> CGRect? {
        guard let scene, let topic = scene.byID[id], topic.folded else { return nil }
        let count = topic.childCount
        guard count > 0 else { return nil }
        return foldedBadgeFrame(for: topic, direction: scene.foldDirection(for: topic), count: count)
    }
    #endif
    private var start: CGPoint?
    private var initialOrigin = CGPoint.zero
    private var rightPan: RightPan?
    private var movingID: String?
    private var dragCursor: CGPoint?
    private var dragOffset = CGPoint.zero
    private var draggedNodes: Set<String> = []
    private var floatingOffset: CGPoint?
    private var floatingDamage: CGRect?
    private var dropTargets: [TopicDropTarget] = []
    private var permissions: [TopicInsertion: Bool] = [:]
    private var dropGuide: DropGuide?
    private var dropMarker: DropMarker?
    private var lastHint: String?
    private var releaseRects: [String: CGRect] = [:]
    private var marquee: Marquee?
    private var curveDrag: CurveDrag?
    private var imageResize: ImageResize?
    private var hasImageResizeCursor = false
    private var linkTool: LinkTool = .off
    private var linkDraft: LinkDraft?
    private var draftPress = false
    private var holdingSpace = false
    private var spacePanned = false
    private var didDrag = false
    private var field: NSTextField?
    private let topicEditorHost = NSView(frame: .zero)
    private var editingTarget: EditTarget?
    private var editingLabel: EditingLabel?
    private var dismissingField = false
    private var viewportMotion: ViewportMotion?
    private var layoutMotion: LayoutMotion?
    private var layoutProgress: CGFloat = 1
    private var frameTimer: Timer?
    private var lastFrame: CFTimeInterval?
    private var gridSize = CGSize.zero
    private var gridPath: CGPath?

    private var motionAllowed: Bool {
        window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.layoutArea)
        setAccessibilityLabel("思维导图画布")
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    deinit { frameTimer?.invalidate() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelDrag()
            frameTimer?.invalidate()
            frameTimer = nil
            lastFrame = nil
            viewportMotion = nil
            layoutMotion = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func replaceScene(_ next: MapScene, animated: Bool) {
        if dragCursor != nil { cancelDrag() }
        if scene?.rootID != next.rootID { previousClick = nil; cancelDrag() }
        if imageResize != nil { cancelDrag() }
        defer {
            committedScene = next
            draftScene = nil
            foldTargets = next.nodes.compactMap { makeFoldControl(for: $0, in: next) }
            if let selectedImageID, next.byID[selectedImageID]?.imageRect == nil { clearImageSelection() }
            foldControl = nil
            releaseRects.removeAll(keepingCapacity: true)
            updateEditingLayout()
        }
        guard let previous = scene, previous.rootID == next.rootID, animated, motionAllowed,
              max(previous.nodes.count, next.nodes.count) <= 500 else {
            layoutMotion = nil
            layoutProgress = 1
            return
        }
        var start: [String: CGRect] = [:]
        for node in next.nodes {
            if let original = releaseRects[node.id] ?? previous.byID[node.id].map(presentationRect) {
                if original != node.rect { start[node.id] = original }
            } else if let parent = node.parent.flatMap({ previous.byID[$0] }) {
                let origin = presentationRect(parent)
                let amount: CGFloat = 0.35
                start[node.id] = node.rect.offsetBy(dx: (origin.midX - node.rect.midX) * amount,
                                                    dy: (origin.midY - node.rect.midY) * amount)
            }
        }
        layoutProgress = start.isEmpty ? 1 : 0
        layoutMotion = start.isEmpty ? nil : LayoutMotion(beginsAt: start, began: CACurrentMediaTime())
        if !start.isEmpty { startFrames() }
    }

    func replaceRelationships(_ records: [MapObject]) {
        guard var current = committedScene else { return }
        current.replaceRelationships(records)
        committedScene = current
        draftScene?.replaceRelationships(records)
        updateEditorFrame()
    }

    func beginLinking(from source: String?) {
        clearImageSelection()
        setFoldControl(nil)
        if let source, let node = scene?.byID[source] {
            linkTool = .connecting(source)
            let rect = presentationRect(node)
            let stub = CGPoint(x: node.direction == .left ? rect.minX - 52 / zoom : rect.maxX + 52 / zoom,
                               y: rect.midY - 15 / zoom)
            let pointer = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
            let at = pointer.flatMap { bounds.contains($0) ? world($0) : nil } ?? stub
            updateLinkDraft(at: rect.contains(at) ? stub : at)
        } else {
            linkTool = .choosingSource
            linkDraft = nil
        }
        needsDisplay = true
        delegate?.canvasLinkModeChanged()
    }

    func endLinking() {
        guard isLinking else { return }
        linkTool = .off
        linkDraft = nil
        draftPress = false
        needsDisplay = true
        delegate?.canvasLinkModeChanged()
    }

    @discardableResult
    func chooseLinkTopic(_ id: String) -> Bool {
        switch linkTool {
        case .off: return false
        case .choosingSource:
            beginLinking(from: id)
        case .connecting(let source):
            if source != id, scene?.byID[id] != nil {
                endLinking()
                delegate?.canvasConnect(from: source, to: id)
            }
        }
        return true
    }

    private func previewCurve(for draft: LinkDraft?) -> RelationshipCurve? {
        guard let draft, let source = relationStart, let origin = scene?.byID[source] else { return nil }
        let node = origin.at(presentationRect(origin))
        if let id = draft.target, let target = scene?.byID[id] {
            return RelationshipCurve(record: [:], from: node, to: target.at(presentationRect(target)))
        }
        let tip = CGRect(x: draft.pointer.x - 0.5, y: draft.pointer.y - 0.5, width: 1, height: 1)
        return RelationshipCurve(record: [:], from: node, to: node.at(tip))
    }

    private func updateLinkDraft(at point: CGPoint?) {
        let previous = linkDraft
        if let source = relationStart, let point {
            let target = hit(point)?.id
            linkDraft = LinkDraft(pointer: point, target: target == source ? nil : target)
        } else {
            linkDraft = nil
        }
        if previous?.target != linkDraft?.target {
            if let previous = previous?.target { invalidateTopic(previous) }
            if let target = linkDraft?.target { invalidateTopic(target) }
        }
        var dirty: CGRect = .null
        if let old = previewCurve(for: previous) { dirty = dirty.union(old.path.controlPointBounds) }
        if let new = previewCurve(for: linkDraft) { dirty = dirty.union(new.path.controlPointBounds) }
        if !dirty.isNull { setNeedsDisplay(viewport(dirty).insetBy(dx: -12, dy: -12)) }
    }

    private var viewportState: Viewport { Viewport(zoom: zoom, origin: origin) }

    private func startFrames() {
        guard frameTimer == nil else { return }
        lastFrame = nil
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.advanceFrame() }
        frameTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func advanceFrame() {
        let now = CACurrentMediaTime()
        let elapsed = min(0.035, max(0, now - (lastFrame ?? now - 1 / 60)))
        lastFrame = now
        if let motion = viewportMotion {
            let linear = min(1, (now - motion.began) / 0.18)
            let progress = 1 - pow(1 - linear, 3)
            zoom = motion.from.zoom + (motion.to.zoom - motion.from.zoom) * progress
            origin = CGPoint(x: motion.from.origin.x + (motion.to.origin.x - motion.from.origin.x) * progress,
                             y: motion.from.origin.y + (motion.to.origin.y - motion.from.origin.y) * progress)
            changedViewport()
            if linear >= 1 { viewportMotion = nil }
        }
        if let motion = layoutMotion {
            let linear = min(1, (now - motion.began) / 0.17)
            layoutProgress = 1 - pow(1 - linear, 3)
            needsDisplay = true
            updateEditorFrame()
            if linear >= 1 { layoutMotion = nil }
        }
        var autoPanning = false
        if let dragCursor, movingID != nil {
            let velocity = edgePanVelocity(at: dragCursor)
            autoPanning = velocity != .zero
            if autoPanning {
                origin.x += velocity.x * elapsed
                origin.y += velocity.y * elapsed
                updateTopicDrag(at: dragCursor)
                needsDisplay = true
            }
        }
        if viewportMotion == nil, layoutMotion == nil, !autoPanning {
            frameTimer?.invalidate()
            frameTimer = nil
            lastFrame = nil
        }
    }

    private func presentationRect(_ node: MapScene.Node) -> CGRect {
        let rect = layoutRect(node)
        if let offset = floatingOffset, draggedNodes.contains(node.id) {
            return rect.offsetBy(dx: offset.x, dy: offset.y)
        }
        return rect
    }

    private func layoutRect(_ node: MapScene.Node) -> CGRect {
        guard let old = layoutMotion?.beginsAt[node.id] else { return node.rect }
        let new = node.rect, t = layoutProgress
        return CGRect(x: old.minX + (new.minX - old.minX) * t, y: old.minY + (new.minY - old.minY) * t,
                      width: old.width + (new.width - old.width) * t, height: old.height + (new.height - old.height) * t)
    }

    private func moveViewport(to target: Viewport, animated: Bool) {
        if animated, motionAllowed, (abs(target.zoom - zoom) > 0.001 || hypot(target.origin.x - origin.x, target.origin.y - origin.y) > 1) {
            viewportMotion = ViewportMotion(from: viewportState, to: target, began: CACurrentMediaTime())
            startFrames()
        } else {
            viewportMotion = nil
            zoom = target.zoom
            origin = target.origin
            changedViewport()
        }
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
        super.updateTrackingAreas()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let previous = frame.size
        super.setFrameSize(newSize)
        if positioned && newSize != previous {
            viewportMotion = nil
            foldControl = nil
            origin.x += (newSize.width - previous.width) / 2
            origin.y += (newSize.height - previous.height) / 2
        }
        updateEditorFrame()
        needsDisplay = true
    }

    func centerOnRoot() {
        guard let scene, let root = scene.byID[scene.rootID] else { return }
        centerViewport(on: root.rect, zoom: 1, animated: false)
    }

    func fit(animated: Bool = false) {
        guard let area = scene?.bounds, !area.isNull, bounds.width > 30, bounds.height > 30 else { return }
        let horizontal = (bounds.width - 66) / max(1, area.width)
        let vertical = (bounds.height - 66) / max(1, area.height)
        let scale = max(0.005, min(1.1, horizontal, vertical))
        centerViewport(on: area, zoom: scale, animated: animated)
    }

    private func centerViewport(on area: CGRect, zoom scale: CGFloat, animated: Bool) {
        let targetOrigin = CGPoint(x: bounds.midX - area.midX * scale, y: bounds.midY - area.midY * scale)
        positioned = true
        moveViewport(to: Viewport(zoom: scale, origin: targetOrigin), animated: animated)
    }

    func zoomBy(_ factor: CGFloat, at anchor: CGPoint? = nil, animated: Bool = false) {
        guard factor.isFinite, factor > 0 else { return }
        let point = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let base = (animated ? viewportMotion?.to : nil) ?? viewportState
        let previous = CGPoint(x: (point.x - base.origin.x) / base.zoom, y: (point.y - base.origin.y) / base.zoom)
        let scale = min(3, max(0.005, base.zoom * factor))
        let targetOrigin = CGPoint(x: point.x - previous.x * scale, y: point.y - previous.y * scale)
        moveViewport(to: Viewport(zoom: scale, origin: targetOrigin), animated: animated)
    }

    func reveal(_ id: String, center: Bool = false) {
        guard let rect = scene?.byID[id]?.rect else { return }
        revealOnCanvas(viewport(rect), center: center)
    }

    private func revealOnCanvas(_ area: CGRect, center: Bool = false, animated: Bool = true) {
        let inset = bounds.insetBy(dx: 38, dy: 40)
        guard center || !inset.contains(area) else { return }
        let x = center || area.width >= inset.width ? inset.midX - area.midX
            : (area.minX < inset.minX ? inset.minX - area.minX : min(0, inset.maxX - area.maxX))
        let y = center || area.height >= inset.height ? inset.midY - area.midY
            : (area.minY < inset.minY ? inset.minY - area.minY : min(0, inset.maxY - area.maxY))
        moveViewport(to: Viewport(zoom: zoom, origin: CGPoint(x: origin.x + x, y: origin.y + y)), animated: animated)
    }

    func beginEditing(_ id: String) {
        guard scene?.byID[id] != nil else { return }
        finishEditing()
        clearImageSelection()
        reveal(id)
        guard let node = scene?.byID[id] else { return }
        let editor = titleField(node.topic.title, label: "主题名称", cell: TopicTitleCell(textCell: node.topic.title))
        editor.isBezeled = false
        editor.isBordered = false
        editor.backgroundColor = node.depth == 0 ? MapColors.root : MapColors.node
        editor.cell?.usesSingleLineMode = false
        editor.cell?.wraps = true
        editor.lineBreakMode = .byWordWrapping
        editor.alignment = .center
        let style = node.displayText.attributes(at: 0, effectiveRange: nil)
        editor.font = style[.font] as? NSFont
        editor.textColor = style[.foregroundColor] as? NSColor
        editor.attributedStringValue = NSAttributedString(string: node.topic.title, attributes: style)
        // The control and the canvas lay out at the same point size. Only the host scales on zoom.
        topicEditorHost.autoresizesSubviews = false
        addSubview(topicEditorHost)
        showTitleField(editor, editing: .topic(id))
        if let input = editor.currentEditor() as? TopicFieldEditor {
            input.textContainer?.lineFragmentPadding = 0
            input.textContainer?.widthTracksTextView = false
            // AppKit can reset typing attributes when it first sizes the active field.
            updateEditorFrame()
            input.defaultParagraphStyle = style[.paragraphStyle] as? NSParagraphStyle
            input.typingAttributes = style
            input.compositionChanged = { [weak self] in self?.updateEditingLayout() }
            NotificationCenter.default.addObserver(self, selector: #selector(topicSelectionMoved(_:)),
                                                   name: NSTextView.didChangeSelectionNotification, object: input)
        }
    }

    func beginEditingBoundary(_ annotation: CanvasAnnotation) {
        finishEditing()
        guard let boundary = scene?.boundaries.first(where: { $0.selection == annotation }) else { return }
        if selectedAnnotation != annotation { chooseAnnotation(annotation) }
        showAnnotationField(boundary.title, label: "外框名称", for: annotation)
    }

    @discardableResult
    func beginEditingRelationship(_ id: String) -> Bool {
        finishEditing()
        guard let scene, let record = scene.relationships.first(where: { $0.id == id }),
              curve(for: record, in: scene) != nil else { return false }
        let annotation = CanvasAnnotation.relationship(id)
        if selectedAnnotation != annotation { chooseAnnotation(annotation) }
        showAnnotationField(record.title, label: "关联名称", for: annotation)
        return true
    }

    private func showAnnotationField(_ title: String, label: String, for annotation: CanvasAnnotation) {
        let editor = titleField(title, label: label)
        editor.isBezeled = false
        editor.isBordered = false
        editor.drawsBackground = false
        editor.cell?.usesSingleLineMode = true
        editor.cell?.isScrollable = true
        switch annotation {
        case .boundary: editor.textColor = MapColors.ink
        case .relationship:
            editor.textColor = MapColors.relationship
            editor.alignment = .center
        }
        showTitleField(editor, editing: .annotation(annotation))
    }

    private func titleField(_ title: String, label: String, cell: NSTextFieldCell? = nil) -> NSTextField {
        let editor = NSTextField(string: title)
        if let cell { editor.cell = cell }
        editor.focusRingType = .none
        editor.backgroundColor = MapColors.control
        editor.lineBreakMode = .byClipping
        editor.isEditable = true
        editor.isSelectable = true
        editor.delegate = self
        editor.setAccessibilityLabel(label)
        return editor
    }

    private func showTitleField(_ editor: NSTextField, editing target: EditTarget) {
        field = editor
        editingTarget = target
        if case .topic = target { topicEditorHost.addSubview(editor) }
        else { addSubview(editor) }
        updateEditorFrame()
        revealEditingLabel()
        editor.selectText(nil)
        needsDisplay = true
    }

    func finishEditing(cancel: Bool = false) {
        guard !dismissingField, let editor = field, let target = editingTarget else { return }
        dismissingField = true
        let text = (editor.currentEditor() as? NSTextView)?.string ?? editor.stringValue
        if let input = (editor.cell as? TopicTitleCell)?.input {
            input.compositionChanged = nil
            NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: input)
        }
        editor.delegate = nil
        editor.removeFromSuperview()
        topicEditorHost.removeFromSuperview()
        field = nil
        editingTarget = nil
        editingLabel = nil
        dismissingField = false
        needsDisplay = true
        if cancel {
            draftScene = nil
            if case .topic(let id) = target, let rect = committedScene?.byID[id]?.rect { revealOnCanvas(viewport(rect), animated: false) }
            return
        }
        defer { draftScene = nil }
        switch target {
        case .topic(let id): delegate?.canvasRename(id, to: text)
        case .annotation(.boundary(let id, let owner)):
            delegate?.canvasRenameBoundary(.boundary(id: id, owner: owner), to: text)
        case .annotation(.relationship(let id)):
            delegate?.canvasRenameRelationship(id, to: text)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) { finishEditing() }

    func controlTextDidChange(_ notification: Notification) {
        updateEditingLayout()
        revealEditingLabel()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch NSStringFromSelector(commandSelector) {
        case "cancelOperation:":
            finishEditing(cancel: true)
            window?.makeFirstResponder(self)
        case "insertNewline:":
            finishEditing()
            window?.makeFirstResponder(self)
        case "insertTab:":
            let creatingTopic: Bool
            if case .topic = editingTarget { creatingTopic = true }
            else { creatingTopic = false }
            finishEditing()
            if creatingTopic { delegate?.canvasPerformed(.child) }
            else { window?.makeFirstResponder(self) }
        case "insertBacktab:":
            finishEditing()
            window?.makeFirstResponder(self)
        default: return false
        }
        return true
    }

    private func updateEditingLayout() {
        guard !dismissingField, case .topic(let id) = editingTarget, let field, let scene,
              let input = field.currentEditor() as? NSTextView else {
            updateEditorFrame()
            return
        }
        if let next = delegate?.canvasPreviewTitle(id, text: input.string, in: scene) {
            draftScene = next
            layoutMotion = nil
            layoutProgress = 1
            foldControl = nil
        }
        updateEditorFrame()
        guard let rect = self.scene?.byID[id]?.rect else { return }
        let textArea = topicEditorHost.frame
        if fitsViewport(textArea) {
            let wholeTopic = viewport(rect).union(textArea)
            revealOnCanvas(fitsViewport(wholeTopic) ? wholeTopic : textArea, animated: false)
        } else {
            revealInsertionPoint(in: input)
        }
    }

    private func fitsViewport(_ area: CGRect) -> Bool {
        area.height <= bounds.height && area.width <= bounds.width
    }

    @objc private func topicSelectionMoved(_ notice: Notification) {
        guard !dismissingField, !fitsViewport(topicEditorHost.frame), let input = notice.object as? TopicFieldEditor,
              input === field?.currentEditor() else { return }
        revealInsertionPoint(in: input)
    }

    private func revealInsertionPoint(in input: NSTextView) {
        guard let manager = input.layoutManager, let container = input.textContainer,
              let length = input.textStorage?.length, input.selectedRange().location != NSNotFound else { return }
        let offset = min(NSMaxRange(input.selectedRange()), length)
        manager.ensureLayout(for: container)
        let glyph: CGRect
        if offset == length && manager.extraLineFragmentTextContainer === container {
            glyph = manager.extraLineFragmentUsedRect
        } else if length > 0 {
            let index = manager.glyphIndexForCharacter(at: min(offset, length - 1))
            glyph = manager.boundingRect(forGlyphRange: NSRange(location: index, length: 1), in: container)
        } else { return }
        let caret = convert(glyph.offsetBy(dx: input.textContainerOrigin.x, dy: input.textContainerOrigin.y), from: input)
        revealOnCanvas(caret, animated: false)
    }

    private func updateEditorFrame() {
        guard let field, let editingTarget else { return }
        switch editingTarget {
        case .topic(let id):
            guard let node = scene?.byID[id] else { return }
            positionTopicEditor(field, on: node)
        case .annotation(let annotation):
            guard let position = annotationLabelAnchor(annotation) else {
                finishEditing(cancel: true)
                return
            }
            let scale = max(1, zoom)
            let size = AnnotationLabel.font.pointSize * scale
            if field.font?.pointSize != size { field.font = .systemFont(ofSize: size, weight: .medium) }
            let text = field.currentEditor()?.string ?? field.stringValue
            let anchor = viewport(CGRect(origin: position.point, size: .zero)).origin
            let frame = AnnotationLabel(text).frame(at: anchor, centered: position.boundaryColor == nil,
                                                    scale: scale, limit: max(24, bounds.width - 80))
            let oldFrame = editingLabel?.frame ?? .null
            editingLabel = EditingLabel(frame: frame, boundaryColor: position.boundaryColor)
            let inputFrame = frame.insetBy(dx: (AnnotationLabel.inset - 1) * scale, dy: 2 * scale)
            if field.frame != inputFrame { field.frame = inputFrame }
            if oldFrame != frame { setNeedsDisplay(oldFrame.union(frame).insetBy(dx: -3, dy: -3)) }
        }
    }

    private func annotationLabelAnchor(_ annotation: CanvasAnnotation) -> (point: CGPoint, boundaryColor: Int?)? {
        guard let scene else { return nil }
        switch annotation {
        case .boundary:
            guard let boundary = scene.boundaries.first(where: { $0.selection == annotation }) else {
                return nil
            }
            return (boundary.titleAnchor, boundary.color)
        case .relationship(let id):
            guard let record = scene.relationships.first(where: { $0.id == id }),
                  let curve = curve(for: record, in: scene) else { return nil }
            return (curve.point(at: 0.5), nil)
        }
    }

    private func revealEditingLabel() {
        guard let frame = editingLabel?.frame, !bounds.insetBy(dx: 12, dy: 12).contains(frame) else { return }
        revealOnCanvas(frame, animated: false)
    }

    private func positionTopicEditor(_ field: NSTextField, on node: MapScene.Node) {
        let displayed = node.at(presentationRect(node))
        let title = displayed.titleRect
        let content = viewport(title)
        guard let font = node.displayText.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return }
        let scale = max(zoom, 11 / font.pointSize)
        let size = CGSize(width: title.width, height: title.height + 6)
        let local = CGRect(origin: .zero, size: size)
        if field.frame != local { field.frame = local }
        let text = field.currentEditor()?.string ?? field.stringValue
        var top = content.midY - title.height * scale / 2
        if node.wrappedTitle == nil,
           let line = titleLine(text, font: font, color: field.textColor ?? MapColors.ink),
           CTLineGetTypographicBounds(line, nil, nil, nil) <= title.width + 0.5 {
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let baseline = field.firstBaselineOffsetFromTop
            if ink.height > 0, ink.midY.isFinite, baseline > 0, baseline < size.height {
                top = content.midY + (ink.midY - baseline) * scale
            }
        }
        let frame = CGRect(x: content.midX - size.width * scale / 2, y: top,
                           width: size.width * scale, height: size.height * scale)
        if field.drawsBackground != (scale > zoom) { field.drawsBackground = scale > zoom }
        let changed = topicEditorHost.frame != frame
        if changed { topicEditorHost.frame = frame }
        if topicEditorHost.bounds.size != size { topicEditorHost.setBoundsSize(size) }
        if let input = field.currentEditor() as? TopicFieldEditor {
            // Keep line breaks independent of the native field's pixel rounding at fractional zoom.
            if let container = input.textContainer, container.size.width != title.width {
                container.size.width = title.width
            }
            if changed {
                // Scrolling the marked text at the old width can leave only a strip of
                // the line painted after the field grows. Redraw at the final geometry.
                input.setNeedsDisplay(input.visibleRect.intersection(input.convert(bounds, from: self)))
                input.inputContext?.invalidateCharacterCoordinates()
            }
        }
    }

    private func changedViewport() {
        foldControl = nil
        needsDisplay = true
        updateEditorFrame()
        delegate?.canvasZoomChanged(zoom)
    }

    override func draw(_ dirtyRect: NSRect) {
        (exportMode ? NSColor.white : MapColors.paper).setFill()
        dirtyRect.fill()
        if !exportMode { drawDots() }
        guard let scene, let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        cg.translateBy(x: origin.x, y: origin.y)
        cg.scaleBy(x: zoom, y: zoom)
        let worldRect = CGRect(origin: world(dirtyRect.origin),
                               size: CGSize(width: dirtyRect.width / zoom, height: dirtyRect.height / zoom))
            .insetBy(dx: -30, dy: -30)
        for var boundary in scene.boundaries {
            if let offset = floatingOffset, case .boundary(_, let owner) = boundary.selection, draggedNodes.contains(owner) {
                boundary.rect = boundary.rect.offsetBy(dx: offset.x, dy: offset.y)
            }
            if worldRect.intersects(boundary.rect.union(boundary.titleRect)) { drawBoundary(boundary) }
        }
        for edge in scene.edges {
            guard let parent = scene.byID[edge.from] else { continue }
            let child = edge.to.flatMap { scene.byID[$0] }
            let line = branchLine(edge, parent: parent, child: child)
            guard line.bounds.insetBy(dx: -2, dy: -2).intersects(worldRect) else { continue }
            let moving = floatingOffset == nil && (draggedNodes.contains(parent.id) || child.map { draggedNodes.contains($0.id) } == true)
            cg.setAlpha(moving ? 0.29 : 1)
            drawBranchLine(line, color: child?.color ?? parent.color, major: parent.depth == 0, in: cg)
        }
        cg.setAlpha(1)
        for var bracket in scene.summaryBrackets {
            guard let topic = scene.byID[bracket.topicID] else { continue }
            let target = presentationRect(topic)
            if let offset = floatingOffset, draggedNodes.contains(bracket.ownerID) {
                bracket.area = bracket.area.offsetBy(dx: offset.x, dy: offset.y)
            }
            if bracket.area.union(target).intersects(worldRect) { drawSummaryBracket(bracket, at: target) }
        }
        var activeCurve: RelationshipCurve?
        for relationship in scene.relationships {
            guard let from = scene.byID[relationship["end1Id"] as? String ?? ""],
                  let to = scene.byID[relationship["end2Id"] as? String ?? ""] else { continue }
            let curve = RelationshipCurve(record: relationship, from: from.at(presentationRect(from)), to: to.at(presentationRect(to)),
                                           edited: curveDrag?.id == relationship.id ? curveDrag?.preview : nil)
            let selected = !exportMode && selectedAnnotation == .relationship(relationship.id)
            guard curve.path.controlPointBounds.insetBy(dx: -33, dy: -33).intersects(worldRect) || selected else { continue }
            cg.setAlpha(floatingOffset == nil && (draggedNodes.contains(from.id) || draggedNodes.contains(to.id)) ? 0.29 : 1)
            drawRelationship(relationship, curve: curve, selected: selected)
            if selected { activeCurve = curve }
        }
        var badges: [(Int, CGRect, Int)] = []
        var frontNodes: [MapScene.Node] = []
        for node in scene.nodes {
            let rect = presentationRect(node)
            let count = !exportMode && node.folded ? node.childCount : 0
            let badge = count > 0 ? foldedBadgeFrame(for: node, direction: scene.foldDirection(for: node), count: count) : .null
            let showsTopic = worldRect.intersects(node.at(rect).occupiedRect), showsBadge = worldRect.intersects(badge)
            guard showsTopic || showsBadge else { continue }
            cg.setAlpha(floatingOffset == nil && draggedNodes.contains(node.id) ? 0.27 : 1)
            if showsTopic {
                let displayed = node.at(rect)
                if floatingOffset != nil && draggedNodes.contains(node.id) { frontNodes.append(displayed) }
                else { drawNode(displayed) }
            }
            if showsBadge { badges.append((count, badge, node.color)) }
        }
        cg.setAlpha(1)
        if let dropMarker { drawDropConnection(dropMarker, in: cg) }
        cg.setAlpha(dropMarker == nil ? 1 : 0.68)
        for node in frontNodes { drawNode(node) }
        cg.setAlpha(1)
        if !exportMode, let foldControl { drawFold(foldControl) }
        for (count, rect, color) in badges { drawFoldedBadge(count, in: rect, color: color) }
        if let activeCurve { drawRelationshipHandles(activeCurve) }
        if !exportMode, let curve = previewCurve(for: linkDraft) {
            drawRelationship([:], curve: curve, selected: false)
        }
        if let movingID, let dragCursor, let original = scene.byID[movingID], !draggedNodes.isEmpty {
            if floatingOffset == nil { drawDragPreview(original, pointer: world(dragCursor), scene: scene, cg: cg) }
            if let dropMarker { drawInsertionSlot(dropMarker) }
        }
        cg.restoreGState()
        if let label = editingLabel, dirtyRect.intersects(label.frame.insetBy(dx: -2, dy: -2)) {
            drawLabelBackground(label.frame, boundaryColor: label.boundaryColor, scale: max(1, zoom))
        }
        if let area = marquee?.area {
            let outline = NSBezierPath(rect: area)
            MapColors.accent.withAlphaComponent(0.095).setFill()
            outline.fill()
            MapColors.accent.withAlphaComponent(0.8).setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    private func drawDots() {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let step: CGFloat = 21
        if gridSize != bounds.size || gridPath == nil {
            let points = CGMutablePath()
            for x in stride(from: -step, through: bounds.width + step, by: step) {
                for y in stride(from: -step, through: bounds.height + step, by: step) {
                    points.addEllipse(in: CGRect(x: x, y: y, width: 1.25, height: 1.25))
                }
            }
            gridSize = bounds.size
            gridPath = points
        }
        guard let gridPath else { return }
        cg.saveGState()
        cg.translateBy(x: origin.x.truncatingRemainder(dividingBy: step), y: origin.y.truncatingRemainder(dividingBy: step))
        cg.setFillColor(MapColors.dot.cgColor)
        cg.addPath(gridPath)
        cg.fillPath()
        cg.restoreGState()
    }

    private func branchLine(_ edge: MapScene.Edge, parent: MapScene.Node, child: MapScene.Node?) -> BranchLine {
        let ends = edge.endpoints(from: presentationRect(parent), to: child.map(presentationRect))
        return BranchLine(start: ends.start, end: ends.end, direction: edge.direction)
    }

    private func drawBranchLine(_ line: BranchLine, color: Int, major: Bool, in cg: CGContext) {
        cg.setLineWidth(major ? 2 : 1.45)
        cg.setLineCap(.round)
        cg.setStrokeColor(MapColors.branch[color].withAlphaComponent(0.79).cgColor)
        cg.addPath(line.path)
        cg.strokePath()
    }

    private func drawBoundary(_ boundary: MapScene.Boundary) {
        let selected = !exportMode && boundary.selection == selectedAnnotation
        let path = NSBezierPath(roundedRect: boundary.rect, xRadius: 11, yRadius: 11)
        MapColors.tint[boundary.color].withAlphaComponent(0.42).setFill()
        path.fill()
        path.lineWidth = selected ? 2 : 1.2
        path.setLineDash([4, 3], count: 2, phase: 0)
        (selected ? MapColors.accent : MapColors.branch[boundary.color].withAlphaComponent(0.73)).setStroke()
        path.stroke()
        if editingTarget != .annotation(boundary.selection), !boundary.title.isEmpty || selected {
            drawLabel(boundary.label, in: boundary.titleRect, boundaryColor: boundary.color, selected: selected)
        }
    }

    private func drawLabelBackground(_ rect: CGRect, boundaryColor: Int?, scale: CGFloat = 1, selected: Bool = true) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 5 * scale, yRadius: 5 * scale)
        let border: NSColor
        if let boundaryColor {
            MapColors.tint[boundaryColor].setFill()
            border = MapColors.branch[boundaryColor]
        } else {
            (exportMode ? NSColor.white : MapColors.paper).setFill()
            border = MapColors.relationship
        }
        path.fill()
        border.withAlphaComponent(selected ? 0.82 : 0.45).setStroke()
        path.lineWidth = scale
        path.stroke()
    }

    private func drawLabel(_ label: AnnotationLabel, in rect: CGRect, boundaryColor: Int?, selected: Bool) {
        drawLabelBackground(rect, boundaryColor: boundaryColor, selected: selected)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = boundaryColor == nil || label.text.isEmpty ? .center : .left
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: label.text.isEmpty ? "+" : label.text, attributes: [
            .font: AnnotationLabel.font, .foregroundColor: boundaryColor == nil ? MapColors.relationship : MapColors.ink,
            .paragraphStyle: paragraph
        ])
        let height = ceil(text.size().height)
        text.draw(in: CGRect(x: rect.minX + AnnotationLabel.inset, y: rect.midY - height / 2,
                             width: rect.width - 2 * AnnotationLabel.inset, height: height))
    }

    private func drawSummaryBracket(_ bracket: MapScene.SummaryBracket, at target: CGRect) {
        let group = bracket.area
        let path = NSBezierPath()
        if bracket.direction.isVertical {
            let up = bracket.direction == .up
            let y = up ? group.minY - 22 : group.maxY + 22
            let arm = up ? y + 5 : y - 5
            path.move(to: CGPoint(x: group.minX, y: arm))
            path.line(to: CGPoint(x: group.minX, y: y))
            path.line(to: CGPoint(x: group.maxX, y: y))
            path.line(to: CGPoint(x: group.maxX, y: arm))
        } else {
            let right = bracket.direction == .right
            let x = right ? group.maxX + 22 : group.minX - 22
            let arm = right ? x - 5 : x + 5
            path.move(to: CGPoint(x: arm, y: group.minY))
            path.line(to: CGPoint(x: x, y: group.minY))
            path.line(to: CGPoint(x: x, y: group.maxY))
            path.line(to: CGPoint(x: arm, y: group.maxY))
        }
        let connector = bracket.connector(to: target)
        path.move(to: connector.start)
        path.line(to: connector.end)
        path.lineWidth = 1.45
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        MapColors.branch[bracket.color].setStroke()
        path.stroke()
    }

    private func relationLabel(_ record: MapObject, curve: RelationshipCurve) -> (label: AnnotationLabel, rect: CGRect)? {
        guard !record.id.isEmpty, !record.title.isEmpty || (!exportMode && selectedAnnotation == .relationship(record.id)) else {
            return nil
        }
        let label = AnnotationLabel(record.title)
        return (label, label.frame(at: curve.point(at: 0.5), centered: true))
    }

    private func drawRelationship(_ relationship: MapObject, curve: RelationshipCurve, selected: Bool) {
        let color = MapColors.relationship
        let path = curve.path
        path.lineWidth = selected ? 2 : 1.45
        if !selected { path.setLineDash([5, 3], count: 2, phase: 0) }
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
        let end = curve.end
        let dx = end.x - curve.second.x, dy = end.y - curve.second.y
        let length = max(1, hypot(dx, dy))
        let x = dx / length, y = dy / length
        let arrow = NSBezierPath()
        arrow.move(to: CGPoint(x: end.x - x * 7 - y * 4, y: end.y - y * 7 + x * 4))
        arrow.line(to: end)
        arrow.line(to: CGPoint(x: end.x - x * 7 + y * 4, y: end.y - y * 7 - x * 4))
        arrow.lineWidth = 1.4
        arrow.stroke()
        if editingTarget != .annotation(.relationship(relationship.id)), let (label, rect) = relationLabel(relationship, curve: curve) {
            drawLabel(label, in: rect, boundaryColor: nil, selected: selected)
        }
    }

    private func drawRelationshipHandles(_ curve: RelationshipCurve) {
        let color = MapColors.relationship
        let guide = NSBezierPath()
        guide.move(to: curve.start)
        guide.line(to: curve.first)
        guide.move(to: curve.end)
        guide.line(to: curve.second)
        guide.lineWidth = 0.9 / zoom
        guide.setLineDash([3 / zoom, 3 / zoom], count: 2, phase: 0)
        color.withAlphaComponent(0.46).setStroke()
        guide.stroke()
        let radius = 4.6 / zoom
        for point in [curve.first, curve.second] {
            let handle = NSBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                    width: radius * 2, height: radius * 2))
            MapColors.control.setFill()
            handle.fill()
            color.setStroke()
            handle.lineWidth = 1.45 / zoom
            handle.stroke()
        }
    }

    private func drawNode(_ node: MapScene.Node, preview: Bool = false) {
        let rect = node.rect
        let root = node.depth == 0
        let major = node.depth == 1
        let highlighted = marquee.flatMap { $0.area == nil ? nil : $0.topics } ?? selectedTopics
        let imageSelected = !exportMode && !preview && selectedImageID == node.id
        let docking = dropMarker != nil && draggedNodes.contains(node.id)
        let chosen = !exportMode && !imageSelected && !docking && (preview ? node.id == selectedID : highlighted.contains(node.id))
        let anchor = !exportMode && !preview && (node.id == relationStart || node.id == linkDraft?.target || node.id == fileDropTopic)
        let corner: CGFloat = root ? 14 : (major ? 9 : 7)
        let path = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)
        if chosen || anchor {
            let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -3, dy: -3), xRadius: corner + 3, yRadius: corner + 3)
            (anchor ? MapColors.relationship : MapColors.accent).setStroke()
            ring.lineWidth = marquee?.area == nil ? 1.7 : max(1.7, 1.9 / zoom)
            ring.stroke()
        }
        (root ? MapColors.root : (major ? MapColors.tint[node.color] : MapColors.node)).setFill()
        path.fill()
        if !root {
            MapColors.branch[node.color].withAlphaComponent(major ? 0.45 : 0.24).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        if let image = node.image, let frame = node.imageRect {
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if imageSelected { drawImageSelection(in: frame) }
        }
        let titleRect = node.titleRect
        if editingTarget != .topic(node.id) { drawTitle(node, in: titleRect) }
        if !node.labelLayout.chips.isEmpty {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [.font: MapScene.LabelLayout.font,
                .foregroundColor: MapColors.ink, .paragraphStyle: paragraph]
            for chip in node.labelLayout.chips {
                let frame = node.chipFrame(chip.frame)
                MapColors.tint[node.color].setFill()
                NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
                (chip.name as NSString).draw(in: frame.insetBy(dx: 5, dy: 1), withAttributes: attributes)
            }
        }
        let symbolColor = root ? MapColors.rootDetail : MapColors.secondary
        for (name, frame) in topicIndicators(node) {
            let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
                .applying(.init(hierarchicalColor: symbolColor))
            let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            symbol?.draw(in: frame,
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func drawImageSelection(in rect: CGRect) {
        let outline = NSBezierPath(rect: rect)
        MapColors.control.setStroke()
        outline.lineWidth = 3 / zoom
        outline.stroke()
        MapColors.accent.setStroke()
        outline.lineWidth = 1.25 / zoom
        outline.stroke()

        let side = min(7 / zoom, max(2 / zoom, min(rect.width, rect.height) / 3))
        let radius = min(side / 4, 1.5 / zoom)
        MapColors.control.setFill()
        for corner in ImageCorner.allCases {
            let point = corner.point(in: rect)
            let handle = NSBezierPath(roundedRect: CGRect(x: point.x - side / 2, y: point.y - side / 2,
                                                         width: side, height: side), xRadius: radius, yRadius: radius)
            handle.fill()
            handle.lineWidth = 1.25 / zoom
            handle.stroke()
        }
    }

    private func topicIndicators(_ node: MapScene.Node) -> [(name: String, frame: CGRect)] {
        let href = node.topic.link
        let link: String
        if node.topic.attachmentPath != nil { link = "paperclip" }
        else if href.hasPrefix("file:") { link = URL(string: href)?.hasDirectoryPath == true ? "folder" : "doc" }
        else if href.hasPrefix("xmind:#") { link = "arrow.turn.down.right" }
        else { link = "link" }
        let symbols = [(!node.topic.markerIDs.isEmpty, "flag"), (!node.topic.link.isEmpty, link),
                       (!node.topic.noteText.isEmpty, "note.text")]
        let right = node.rect.maxX - (node.depth == 0 ? 15 : 20)
        let top = node.titleRect.midY - 5.5
        return symbols.filter(\.0).enumerated().map { index, symbol in
            (symbol.1, CGRect(x: right - CGFloat(index * 15), y: top, width: 11, height: 11))
        }
    }

    private func titleLine(_ text: String, font: NSFont, color: NSColor) -> CTLine? {
        guard !text.isEmpty, text.rangeOfCharacter(from: .newlines) == nil else { return nil }
        let title = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor
        ])
        return CTLineCreateWithAttributedString(title)
    }

    private func drawTitle(_ node: MapScene.Node, in rect: CGRect) {
        if let wrapped = node.wrappedTitle {
            wrapped.draw(in: rect)
            return
        }
        let title = node.displayText
        if let font = title.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
           let line = titleLine(title.string, font: font, color: node.depth == 0 ? .white : MapColors.ink),
           let cg = NSGraphicsContext.current?.cgContext,
           CTLineGetTypographicBounds(line, nil, nil, nil) <= rect.width + 0.5 {
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            if ink.height > 0, ink.midY.isFinite {
                let matrix = cg.textMatrix, position = cg.textPosition
                cg.saveGState()
                cg.translateBy(x: rect.midX - ink.midX, y: rect.midY + ink.midY)
                cg.scaleBy(x: 1, y: -1)
                cg.textMatrix = .identity
                cg.textPosition = .zero
                CTLineDraw(line, cg)
                cg.restoreGState()
                cg.textMatrix = matrix
                cg.textPosition = position
                return
            }
        }
        title.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    private func foldFrame(_ control: FoldControl) -> CGRect {
        let radius = max(6, min(9, 7 * zoom)) / zoom
        return CGRect(x: control.center.x - radius, y: control.center.y - radius, width: radius * 2, height: radius * 2)
    }

    private func drawFold(_ control: FoldControl) {
        let rect = foldFrame(control)
        let oval = NSBezierPath(ovalIn: rect)
        MapColors.control.setFill()
        oval.fill()
        MapColors.branch[control.color].setStroke()
        oval.lineWidth = 1 / zoom
        oval.stroke()
        let minus = NSBezierPath()
        let arm = rect.width * 0.22
        minus.move(to: CGPoint(x: rect.midX - arm, y: rect.midY))
        minus.line(to: CGPoint(x: rect.midX + arm, y: rect.midY))
        minus.lineWidth = 1.1 / zoom
        minus.stroke()
    }

    private func foldedBadgeFrame(for node: MapScene.Node, direction: MapScene.Direction, count: Int) -> CGRect {
        let scale = max(0.84, min(1.35, zoom)) / zoom
        let height = 18 * scale
        let width = max(18, 8 + 7 * CGFloat(String(count).count)) * scale
        let gap = 5 * scale
        let rect = presentationRect(node)
        let center: CGPoint
        switch direction {
        case .right: center = CGPoint(x: rect.maxX + gap + width / 2, y: rect.midY)
        case .left: center = CGPoint(x: rect.minX - gap - width / 2, y: rect.midY)
        case .down: center = CGPoint(x: rect.midX, y: node.at(rect).occupiedRect.maxY + gap + height / 2)
        case .up: center = CGPoint(x: rect.midX, y: rect.minY - gap - height / 2)
        }
        return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }

    private func drawFoldedBadge(_ count: Int, in rect: CGRect, color: Int) {
        let badge = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        MapColors.control.setFill()
        badge.fill()
        MapColors.branch[color].setStroke()
        badge.lineWidth = 1 / zoom
        badge.stroke()
        let number = NSAttributedString(string: String(count), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11 * rect.height / 18, weight: .semibold),
            .foregroundColor: MapColors.ink
        ])
        let size = number.size()
        number.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    private func foldedTopic(at point: CGPoint) -> String? {
        guard let scene else { return nil }
        return scene.nodes.reversed().first { node in
            guard node.folded else { return false }
            let count = node.childCount
            guard count > 0 else { return false }
            let frame = foldedBadgeFrame(for: node, direction: scene.foldDirection(for: node), count: count)
            return frame.insetBy(dx: -4 / zoom, dy: -4 / zoom).contains(point)
        }?.id
    }

    private func marker(for insertion: TopicInsertion, in scene: MapScene) -> DropMarker? {
        guard let node = scene.byID[insertion.target] else { return nil }
        let rect = layoutRect(node)
        let unit = min(1.6, 1 / zoom)
        let direction = insertion.rootSide.map { $0 == .left ? MapScene.Direction.left : .right } ?? node.direction
        let vertical = direction.isVertical
        let size = CGSize(width: (vertical ? 9 : 29) * unit, height: (vertical ? 29 : 9) * unit)
        func slot(at center: CGPoint) -> CGRect {
            CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        }
        if insertion.placement == .inside {
            let edge = MapScene.Edge(from: node.id, to: nil, direction: direction)
            let start = edge.endpoints(from: rect, to: nil).start
            var center = start
            let offset = 52 * unit + (vertical ? size.height : size.width) / 2
            switch direction {
            case .right: center.x += offset
            case .left: center.x -= offset
            case .down: center.y = node.at(rect).occupiedRect.maxY + offset
            case .up: center.y -= offset
            }
            let mark = slot(at: center)
            let end = edge.endpoints(from: rect, to: mark).end
            return DropMarker(slot: mark, connector: BranchLine(start: start, end: end, direction: direction),
                              parentOutline: rect.insetBy(dx: -3 * unit, dy: -3 * unit))
        }
        let before = insertion.placement == .before
        let occupied = node.at(rect).occupiedRect
        let edge = vertical ? (before ? occupied.minX : occupied.maxX) : (before ? occupied.minY : occupied.maxY)
        var gap = 15 * unit
        if let parent = node.parent.flatMap({ scene.byID[$0] }) {
            let distances = parent.topic.children().compactMap { child -> CGFloat? in
                guard !draggedNodes.contains(child.id), let other = scene.byID[child.id], other.direction == direction else { return nil }
                let area = other.occupiedRect
                let distance = vertical ? (before ? edge - area.maxX : area.minX - edge)
                                        : (before ? edge - area.maxY : area.minY - edge)
                return distance > 0 ? distance : nil
            }
            if let distance = distances.min() { gap = min(29 * unit, distance / 2) }
        }
        let axis = edge + (before ? -gap : gap)
        let center = vertical ? CGPoint(x: axis, y: rect.midY) : CGPoint(x: rect.midX, y: axis)
        return DropMarker(slot: slot(at: center), connector: nil, parentOutline: nil)
    }

    private func drawDropConnection(_ marker: DropMarker, in cg: CGContext) {
        let unit = min(1.6, 1 / zoom)
        MapColors.accent.setStroke()
        if let outline = marker.parentOutline {
            let path = NSBezierPath(roundedRect: outline, xRadius: 9, yRadius: 9)
            path.lineWidth = 1.6 * unit
            path.stroke()
        }
        if let line = marker.connector {
            cg.setLineWidth(2 * unit)
            cg.addPath(line.path)
            cg.strokePath()
        }
    }

    private func drawInsertionSlot(_ marker: DropMarker) {
        let unit = min(1.6, 1 / zoom)
        let shape = NSBezierPath(roundedRect: marker.slot, xRadius: 3 * unit, yRadius: 3 * unit)
        MapColors.paper.setStroke()
        shape.lineWidth = 4 * unit
        shape.stroke()
        if marker.connector != nil {
            MapColors.accent.setStroke()
            shape.lineWidth = 2 * unit
            shape.stroke()
        } else {
            MapColors.accent.setFill()
            shape.fill()
        }
    }

    private func dragTranslation(for node: MapScene.Node, pointer: CGPoint) -> CGPoint {
        let previous = layoutRect(node)
        return CGPoint(x: pointer.x - dragOffset.x - previous.minX, y: pointer.y - dragOffset.y - previous.minY)
    }

    private func drawDragPreview(_ original: MapScene.Node, pointer: CGPoint, scene: MapScene, cg: CGContext) {
        let delta = dragTranslation(for: original, pointer: pointer)
        cg.saveGState()
        cg.translateBy(x: delta.x, y: delta.y)
        let snapped: Bool
        if case .insert = dropGuide { snapped = true } else { snapped = false }
        cg.setAlpha(dropGuide == nil ? 0.54 : (snapped ? 0.76 : 0.91))
        if draggedNodes.count <= 24 {
            for edge in scene.edges where draggedNodes.contains(edge.from) {
                guard let parent = scene.byID[edge.from] else { continue }
                let child = edge.to.flatMap { scene.byID[$0] }
                if let child, !draggedNodes.contains(child.id) { continue }
                let line = branchLine(edge, parent: parent, child: child)
                drawBranchLine(line, color: child?.color ?? parent.color, major: parent.depth == 0, in: cg)
            }
            for node in scene.nodes where draggedNodes.contains(node.id) {
                drawNode(node.at(presentationRect(node)), preview: true)
            }
        } else {
            drawNode(original.at(presentationRect(original)), preview: true)
        }
        cg.restoreGState()
    }

    private func world(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - origin.x) / zoom, y: (point.y - origin.y) / zoom) }

    func viewport(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * zoom + origin.x, y: rect.minY * zoom + origin.y, width: rect.width * zoom, height: rect.height * zoom)
    }

    private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    private func hit(_ point: CGPoint) -> MapScene.Node? {
        scene?.nodes.reversed().first { node in
            let rect = presentationRect(node)
            if rect.contains(point) { return true }
            let local = CGPoint(x: point.x - rect.minX, y: point.y - rect.maxY)
            return node.labelLayout.chips.contains { $0.frame.contains(local) }
        }
    }

    private func imageResizeHandle(at point: CGPoint) -> (id: String, corner: ImageCorner, frame: CGRect)? {
        let radius = 8 / zoom
        guard let id = selectedImageID, let node = scene?.byID[id],
              let frame = node.at(presentationRect(node)).imageRect,
              frame.insetBy(dx: -radius, dy: -radius).contains(point) else { return nil }
        let nearest = ImageCorner.allCases.map { corner in
            let center = corner.point(in: frame)
            return (corner: corner, distance: hypot(point.x - center.x, point.y - center.y))
        }.min { $0.distance < $1.distance }
        guard let nearest, nearest.distance <= radius else { return nil }
        return (id, nearest.corner, frame)
    }

    private func setImageResizeCursor(_ corner: ImageCorner?) {
        if let corner { corner.cursor.set() }
        else if hasImageResizeCursor { NSCursor.arrow.set() }
        hasImageResizeCursor = corner != nil
    }

    private func updateImageResize(to pointer: CGPoint) {
        guard var resize = imageResize, let start, let committedScene,
              let topic = committedScene.byID[resize.id] else { return }
        let area = bounds.insetBy(dx: 14, dy: 14)
        guard area.width > 0, area.height > 0 else { return }
        let anchor = resize.corner.opposite.point(in: resize.frame)
        let corner = resize.corner.point(in: resize.frame)
        let diagonal = CGPoint(x: corner.x - anchor.x, y: corner.y - anchor.y)
        let offset = CGPoint(x: (pointer.x - start.x) / resize.viewport.zoom, y: (pointer.y - start.y) / resize.viewport.zoom)
        let squaredLength = diagonal.x * diagonal.x + diagonal.y * diagonal.y
        guard squaredLength > 0 else { return }
        let scale = 1 + (offset.x * diagonal.x + offset.y * diagonal.y) / squaredLength
        let aspect = resize.frame.height / resize.frame.width
        let imageLimit = MapScene.maximumImageDimension / max(1, aspect)
        let minimum = min(topic.widthWithoutImage, imageLimit)
        let padding = topic.imageLayoutPadding
        let nextZoom = max(0.005, min(resize.viewport.zoom, area.width / (minimum + padding.width),
                                      area.height / (minimum * aspect + padding.height)))
        let maximum = min(imageLimit, area.width / nextZoom - padding.width,
                          (area.height / nextZoom - padding.height) / aspect)
        let width = min(maximum, max(minimum, resize.frame.width * scale))
        let size = CGSize(width: width, height: width * aspect)
        guard size != (resize.draftSize ?? resize.frame.size),
              let next = delegate?.canvasPreviewImageSize(resize.id, size: size, in: committedScene),
              let resizedTopic = next.byID[resize.id], let frame = resizedTopic.imageRect else { return }

        resize.draftSize = size
        imageResize = resize
        layoutMotion = nil
        layoutProgress = 1
        draftScene = next
        let zoomChanged = zoom != nextZoom
        zoom = nextZoom
        // Leave the opposite corner in place wherever the resized image still fits.
        let pinned = resize.corner.opposite.point(in: frame)
        origin = CGPoint(x: resize.anchor.x - pinned.x * zoom, y: resize.anchor.y - pinned.y * zoom)
        let displayed = viewport(resizedTopic.rect)
        let x = min(max(displayed.minX, area.minX), max(area.minX, area.maxX - displayed.width))
        let y = min(max(displayed.minY, area.minY), max(area.minY, area.maxY - displayed.height))
        origin.x += x - displayed.minX
        origin.y += y - displayed.minY
        if zoomChanged { delegate?.canvasZoomChanged(zoom) }
    }

    private func finishImageResize(commit: Bool) {
        guard let resize = imageResize else { return }
        imageResize = nil
        if commit, let size = resize.draftSize,
           abs(size.width - resize.frame.width) > 0.25 || abs(size.height - resize.frame.height) > 0.25 {
            delegate?.canvasResizeImage(resize.id, to: size)
        }
        if draftScene != nil {
            draftScene = nil
            let zoomChanged = zoom != resize.viewport.zoom
            zoom = resize.viewport.zoom
            origin = resize.viewport.origin
            if zoomChanged { delegate?.canvasZoomChanged(zoom) }
        }
    }

    func clearImageSelection() {
        if imageResize != nil { cancelDrag() }
        selectedImageID = nil
        setImageResizeCursor(nil)
    }

    private func curve(for record: MapObject, in scene: MapScene, edited: RelationshipControls? = nil) -> RelationshipCurve? {
        guard let a = scene.byID[record["end1Id"] as? String ?? ""],
              let b = scene.byID[record["end2Id"] as? String ?? ""] else { return nil }
        return RelationshipCurve(record: record, from: a.at(presentationRect(a)), to: b.at(presentationRect(b)), edited: edited)
    }

    private func hitCurve(_ point: CGPoint) -> (String, RelationshipCurve)? {
        guard let scene else { return nil }
        let radius = 8 / zoom
        for record in scene.relationships.reversed() where !record.id.isEmpty {
            guard let candidate = curve(for: record, in: scene) else { continue }
            if relationLabel(record, curve: candidate)?.rect.insetBy(dx: -5, dy: -4).contains(point) == true ||
                candidate.touches(point, within: radius) { return (record.id, candidate) }
        }
        return nil
    }

    private func hitBoundary(_ point: CGPoint) -> MapScene.Boundary? {
        let stickiness = 6 / zoom
        return scene?.boundaries.reversed().first { boundary in
            let rect = boundary.rect
            let nearBorder = rect.insetBy(dx: -stickiness, dy: -stickiness).contains(point)
                && !rect.insetBy(dx: stickiness, dy: stickiness).contains(point)
            let hasLabel = !boundary.title.isEmpty || selectedAnnotation == boundary.selection
            return nearBorder || (hasLabel && boundary.titleRect.contains(point))
        }
    }

    private func chooseAnnotation(_ annotation: CanvasAnnotation?) {
        selectedAnnotation = annotation
        delegate?.canvasAnnotationChanged(annotation)
    }

    private func selectedCurveHandle(at point: CGPoint) -> (id: String, curve: RelationshipCurve, part: CurvePart)? {
        guard case .relationship(let id) = selectedAnnotation, let scene,
              let record = scene.relationships.first(where: { $0.id == id }), let curve = curve(for: record, in: scene) else { return nil }
        let radius = 10 / zoom
        for (handle, part) in [(curve.first, CurvePart.first), (curve.second, .second)] {
            if hypot(point.x - handle.x, point.y - handle.y) <= radius { return (id, curve, part) }
        }
        return nil
    }

    private func beginCurveDrag(id: String, curve: RelationshipCurve, part: CurvePart, at point: CGPoint, editOnClick: Bool = false) {
        chooseAnnotation(.relationship(id))
        curveDrag = CurveDrag(id: id, part: part, from: point, original: curve.controls, preview: curve.controls,
                              editOnClick: editOnClick)
    }

    private func updateCurveDrag(at point: CGPoint) {
        guard var drag = curveDrag else { return }
        let previous = drag.preview
        let delta = CGPoint(x: point.x - drag.from.x, y: point.y - drag.from.y)
        if drag.part != .second {
            drag.preview.first = CGPoint(x: drag.original.first.x + delta.x, y: drag.original.first.y + delta.y)
        }
        if drag.part != .first {
            drag.preview.second = CGPoint(x: drag.original.second.x + delta.x, y: drag.original.second.y + delta.y)
        }
        curveDrag = drag
        guard let scene, let record = scene.relationships.first(where: { $0.id == drag.id }),
              let before = curve(for: record, in: scene, edited: previous),
              let after = curve(for: record, in: scene, edited: drag.preview) else { return }
        var changed = before.path.controlPointBounds.union(after.path.controlPointBounds)
        if let label = relationLabel(record, curve: before) {
            changed = changed.union(label.rect.insetBy(dx: -4, dy: -2))
        }
        if let label = relationLabel(record, curve: after) {
            changed = changed.union(label.rect.insetBy(dx: -4, dy: -2))
        }
        setNeedsDisplay(viewport(changed).insetBy(dx: -16, dy: -16))
    }

    private func updateMarquee(from start: CGPoint, to current: CGPoint) {
        guard var selection = marquee else { return }
        let area = CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                          width: abs(current.x - start.x), height: abs(current.y - start.y))
        let worldArea = CGRect(origin: world(area.origin), size: CGSize(width: area.width / zoom, height: area.height / zoom))
        let hits = scene?.nodes.compactMap { presentationRect($0).intersects(worldArea) ? $0.id : nil } ?? []
        selection.area = area
        selection.topics = selection.initial.union(hits)
        marquee = selection
        hint("已选中 \(selection.topics.count) 个主题")
        needsDisplay = true
    }

    private func invalidateTopic(_ id: String) {
        guard let node = scene?.byID[id] else { return }
        setNeedsDisplay(viewport(node.at(presentationRect(node)).occupiedRect).insetBy(dx: -9, dy: -9))
    }

    private func setFoldControl(_ control: FoldControl?) {
        guard foldControl != control else { return }
        if let previous = foldControl { setNeedsDisplay(viewport(foldFrame(previous)).insetBy(dx: -2, dy: -2)) }
        foldControl = control
        if let control { setNeedsDisplay(viewport(foldFrame(control)).insetBy(dx: -2, dy: -2)) }
    }

    private func foldHitFrame(_ control: FoldControl) -> CGRect {
        foldFrame(control).insetBy(dx: -5 / zoom, dy: -5 / zoom)
    }

    private func foldControl(at point: CGPoint, over node: MapScene.Node?) -> FoldControl? {
        guard !isLinking, let scene else { return nil }
        if let foldControl, foldHitFrame(foldControl).contains(point) {
            return foldControl
        }
        guard layoutMotion == nil else { return nil }
        if node == nil || (node?.parent == nil && node?.depth == 1),
           let near = foldTargets.reversed().first(where: { foldHitFrame($0).contains(point) }) { return near }
        guard node == nil else { return nil }
        let radius = 5 / zoom
        for edge in scene.edges.reversed() {
            guard let parent = scene.byID[edge.from] else { continue }
            let child = edge.to.flatMap { scene.byID[$0] }
            if let child, child.parent != parent.id { continue }
            let line = branchLine(edge, parent: parent, child: child)
            if line.touches(point, radius: radius) {
                return makeFoldControl(for: parent, in: scene)
            }
        }
        for bracket in scene.summaryBrackets.reversed() {
            guard let owner = scene.byID[bracket.ownerID], owner.topic.children().isEmpty,
                  let topic = scene.byID[bracket.topicID] else { continue }
            let ends = bracket.connector(to: presentationRect(topic))
            let line = BranchLine(start: ends.start, end: ends.end, direction: bracket.direction)
            if line.touches(point, radius: radius) {
                return makeFoldControl(for: owner, in: scene)
            }
        }
        return nil
    }

    private func makeFoldControl(for parent: MapScene.Node, in scene: MapScene) -> FoldControl? {
        switch scene.foldAnchors[parent.id] {
        case .branch(let edge):
            let child = edge.to.flatMap { scene.byID[$0] }
            let ends = edge.endpoints(from: parent.rect, to: child?.rect)
            let line = BranchLine(start: ends.start, end: ends.end, direction: edge.direction)
            return FoldControl(parent: parent.id, center: line.center, color: child?.color ?? parent.color)
        case .summary(let bracket):
            guard let topic = scene.byID[bracket.topicID] else { return nil }
            let ends = bracket.connector(to: topic.rect)
            let line = BranchLine(start: ends.start, end: ends.end, direction: bracket.direction)
            return FoldControl(parent: parent.id, center: line.center, color: bracket.color)
        case nil: return nil
        }
    }

    private func edgePanVelocity(at point: CGPoint) -> CGPoint {
        guard bounds.insetBy(dx: -16, dy: -16).contains(point) else { return .zero }
        let edge: CGFloat = 32
        let horizontal = max(0, edge - point.x) - max(0, point.x - (bounds.width - edge))
        let vertical = max(0, edge - point.y) - max(0, point.y - (bounds.height - edge))
        return CGPoint(x: horizontal * 16, y: vertical * 16)
    }

    private func recordDrag(of topic: MapObject) {
        var pending = [topic]
        while let item = pending.popLast() {
            draggedNodes.insert(item.id)
            pending.append(contentsOf: item.children())
            pending.append(contentsOf: item.children("summary"))
        }
    }

    private func beginTopicDrag(_ node: MapScene.Node) {
        recordDrag(of: node.topic)
        guard let scene else { return }
        dropTargets = scene.nodes.reversed().compactMap { item in
            guard !draggedNodes.contains(item.id) else { return nil }
            return TopicDropTarget(id: item.id, rect: item.rect, direction: item.direction, allowsSiblings: item.parent != nil,
                                   balancedRoot: item.depth == 0 && scene.layout == .balanced)
        }
        guard node.parent == nil else { return }
        floatingOffset = .zero
        // Links to another branch can span the canvas. For unannotated drags, only repaint the moving subtree.
        guard scene.relationships.allSatisfy({ link in
            !["end1Id", "end2Id"].contains { key in (link[key] as? String).map(draggedNodes.contains) == true }
        }), !scene.boundaries.contains(where: { boundary in
            if case .boundary(_, let owner) = boundary.selection { return draggedNodes.contains(owner) }
            return false
        }), !scene.summaryBrackets.contains(where: { draggedNodes.contains($0.ownerID) }) else { return }
        var area = CGRect.null
        for id in draggedNodes {
            guard let item = scene.byID[id] else { continue }
            area = area.union(item.at(layoutRect(item)).occupiedRect)
            if item.folded && item.childCount > 0 {
                area = area.union(foldedBadgeFrame(for: item, direction: scene.foldDirection(for: item), count: item.childCount))
            }
        }
        floatingDamage = area.insetBy(dx: -8 / zoom, dy: -8 / zoom)
    }

    private func updateTopicDrag(at point: CGPoint) {
        guard let movingID, let scene, let node = scene.byID[movingID] else { return }
        let oldOffset = floatingOffset, previous = dropGuide?.insertion
        dragCursor = point
        if floatingOffset != nil { floatingOffset = dragTranslation(for: node, pointer: world(point)) }
        updateGuide(at: point, previous: previous)
        let next = dropGuide?.insertion
        if previous != next {
            if let old = dropMarker { setNeedsDisplay(viewport(old.bounds).insetBy(dx: -6, dy: -6)) }
            dropMarker = next.flatMap { marker(for: $0, in: scene) }
            if let new = dropMarker { setNeedsDisplay(viewport(new.bounds).insetBy(dx: -6, dy: -6)) }
        }
        if let area = floatingDamage, let oldOffset, let floatingOffset {
            setNeedsDisplay(viewport(area.offsetBy(dx: oldOffset.x, dy: oldOffset.y)))
            setNeedsDisplay(viewport(area.offsetBy(dx: floatingOffset.x, dy: floatingOffset.y)))
        } else { needsDisplay = true }
    }

    private func hint(_ newValue: String?) {
        guard newValue != lastHint else { return }
        lastHint = newValue
        delegate?.canvasDragHint(newValue)
    }

    private func allowed(_ insertion: TopicInsertion, movingID: String) -> Bool {
        if let cached = permissions[insertion] { return cached }
        let permitted = delegate?.canvasCanMove(movingID, onto: insertion.target, placement: insertion.placement) == true
        permissions[insertion] = permitted
        return permitted
    }

    private func updateGuide(at current: CGPoint, previous: TopicInsertion?) {
        dropGuide = nil
        guard let movingID, let scene, bounds.contains(current) else {
            hint("释放到画布内以移动主题")
            return
        }
        let point = world(current)
        let unit = min(1.6, 1 / zoom)
        guard let original = scene.byID[movingID] else { return }
        let translation = dragTranslation(for: original, pointer: point)
        let moving = layoutRect(original).offsetBy(dx: translation.x, dy: translation.y)
        var nearest: (TopicInsertion, CGFloat)?
        var blocked = floatingOffset == nil && draggedNodes.contains { scene.byID[$0]?.rect.contains(point) == true }
        for target in dropTargets {
            let hit = target.candidate(at: point, unit: unit, previous: previous)
                ?? target.edgeContact(with: moving, pointer: point, unit: unit, previous: previous)
            guard let (guide, score) = hit,
                  score < (nearest?.1 ?? .infinity) else { continue }
            guard allowed(guide, movingID: movingID) else {
                if target.rect.contains(point) { blocked = true }
                continue
            }
            nearest = (guide, score)
        }

        if let (guide, score) = nearest, (!blocked || score <= -16 * unit), let target = scene.byID[guide.target] {
            dropGuide = .insert(guide)
            if guide == previous { return }
            let title = String(target.topic.displayTitle.prefix(18))
            switch guide.placement {
            case .inside:
                if let side = guide.rootSide, target.depth == 0 {
                    hint(side == .left ? "放到中心主题左侧" : "放到中心主题右侧")
                } else {
                    hint("放到「\(title)」下作为子主题")
                }
            case .before: hint("插入到「\(title)」\(target.direction.isVertical ? "左边" : "前面")")
            case .after: hint("插入到「\(title)」\(target.direction.isVertical ? "右边" : "后面")")
            }
        } else if !blocked {
            let position = CGPoint(x: point.x - dragOffset.x, y: point.y - dragOffset.y)
            dropGuide = .float(position)
            hint(original.parent == nil ? "移动自由主题" : "松手后放为自由主题")
        } else {
            hint("移到其他主题旁边，或拖到空白处")
        }
    }

    private func cancelDrag() {
        if imageResize != nil {
            finishImageResize(commit: false)
            setImageResizeCursor(nil)
        }
        start = nil
        rightPan = nil
        dragCursor = nil
        movingID = nil
        pressedFold = nil
        floatingOffset = nil
        floatingDamage = nil
        draggedNodes.removeAll(keepingCapacity: true)
        dropTargets.removeAll(keepingCapacity: true)
        permissions.removeAll(keepingCapacity: true)
        dropGuide = nil
        dropMarker = nil
        marquee = nil
        curveDrag = nil
        draftPress = false
        didDrag = false
        hint(nil)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        let point = world(local(event))
        if relationStart != nil { updateLinkDraft(at: point) }
        let handle = holdingSpace ? nil : imageResizeHandle(at: point)
        setImageResizeCursor(handle?.corner)
        guard start == nil, rightPan == nil, !isEditing, !holdingSpace, !isLinking else { return }
        let node = hit(point)
        let badge = foldedTopic(at: point)
        let control = badge == nil ? foldControl(at: point, over: node) : nil
        setFoldControl(control)
        guard let node, node.id != selectedID, handle == nil, selectedTopics.count <= 1,
              event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
              !(window?.firstResponder is NSTextView), control == nil, badge == nil,
              selectedCurveHandle(at: point) == nil else { return }
        delegate?.canvasHovered(node.id)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        setFoldControl(nil)
        if imageResize == nil { setImageResizeCursor(nil) }
        if !draftPress, relationStart != nil { updateLinkDraft(at: nil) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !localFileURLs(from: sender.draggingPasteboard).isEmpty else { return [] }
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSourceOperationMask.contains(.copy) else { fileDropTopic = nil; return [] }
        let point = world(convert(sender.draggingLocation, from: nil))
        fileDropTopic = hit(point)?.id
        setFoldControl(nil)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { fileDropTopic = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        fileDropTopic = nil
        let urls = localFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty, let delegate else { return false }
        let point = world(convert(sender.draggingLocation, from: nil))
        let topic = hit(point)?.id
        delegate.canvasImportFiles(urls, topic: topic, at: point)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let prior = previousClick
        previousClick = nil
        finishEditing()
        window?.makeFirstResponder(self)
        viewportMotion = nil
        cancelDrag()
        let point = local(event)
        let worldPoint = world(point)
        start = point
        didDrag = false
        initialOrigin = origin
        if holdingSpace { spacePanned = true; return }
        // AppKit keeps counting clicks even when folding moves or removes the original target.
        if event.clickCount > 1, prior == .fold {
            previousClick = .fold
            start = nil
            return
        }
        let additive = !event.modifierFlags.intersection([.shift, .command]).isEmpty
        let plainClick = event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty
        let node = hit(worldPoint)
        if isLinking {
            if !additive, let node {
                if relationStart == nil { chooseLinkTopic(node.id) }
                draftPress = true
                if node.id != relationStart { updateLinkDraft(at: worldPoint) }
                return
            }
            endLinking()
        }
        if !additive {
            let control = foldControl(at: worldPoint, over: node)
            let id = foldedTopic(at: worldPoint) ?? control.flatMap { foldHitFrame($0).contains(worldPoint) ? $0.parent : nil }
            if let id {
                previousClick = .fold
                if event.clickCount == 1 { pressedFold = id } else { start = nil }
                return
            }
        }
        if !additive, event.clickCount == 1, let handle = imageResizeHandle(at: worldPoint) {
            let anchor = handle.corner.opposite.point(in: viewport(handle.frame))
            imageResize = ImageResize(id: handle.id, corner: handle.corner, frame: handle.frame, anchor: anchor, viewport: viewportState)
            setImageResizeCursor(handle.corner)
            return
        }
        if let handle = selectedCurveHandle(at: worldPoint) {
            beginCurveDrag(id: handle.id, curve: handle.curve, part: handle.part, at: worldPoint)
            return
        }
        if let node {
            if !additive, node.at(presentationRect(node)).imageRect?.contains(worldPoint) == true {
                delegate?.canvasSelected(node.id)
                selectedImageID = node.id
                setFoldControl(nil)
                if event.clickCount == 1, node.depth > 0, node.parent == nil {
                    movingID = node.id
                    let rect = presentationRect(node)
                    dragOffset = CGPoint(x: worldPoint.x - rect.minX, y: worldPoint.y - rect.minY)
                } else { start = nil }
                return
            }
            if !additive, event.clickCount == 1 {
                let displayed = node.at(presentationRect(node))
                let chip = displayed.labelLayout.chips.contains { displayed.chipFrame($0.frame).contains(worldPoint) }
                let indicator = topicIndicators(displayed).first {
                    $0.name != "flag" && $0.frame.insetBy(dx: -2, dy: -3).contains(worldPoint)
                }
                if chip || indicator != nil {
                    start = nil
                    delegate?.canvasSelected(node.id)
                    if chip { delegate?.showTopicInspector(.labels, id: node.id) }
                    else if indicator?.name == "note.text" { delegate?.showTopicInspector(.note, id: node.id) }
                    else { delegate?.canvasOpenLink(node.id) }
                    return
                }
            }
            if event.clickCount == 1, additive {
                var toggled = selectedTopics
                if toggled.remove(node.id) == nil { toggled.insert(node.id) }
                start = nil
                delegate?.canvasSelectionChanged(toggled, primary: toggled.contains(node.id) ? node.id : nil)
                return
            }
            delegate?.canvasSelected(node.id)
            if event.clickCount == 2 { beginEditing(node.id); start = nil }
            else if node.depth > 0 && delegate?.canvasCanFloat(node.id) == true {
                movingID = node.id
                let rect = presentationRect(node)
                dragOffset = CGPoint(x: worldPoint.x - rect.minX, y: worldPoint.y - rect.minY)
            } else { start = nil }
        } else {
            let click: BackgroundClick
            if let (id, curve) = hitCurve(worldPoint) {
                let wantsName = scene?.relationships.first { $0.id == id }.map { record in
                    record.title.isEmpty && relationLabel(record, curve: curve)?.rect.contains(worldPoint) == true
                } ?? false
                if selectedAnnotation == .relationship(id), !additive, event.clickCount == 1,
                   wantsName || curve.touches(worldPoint, within: 5 / zoom) {
                    beginCurveDrag(id: id, curve: curve, part: .line, at: worldPoint, editOnClick: wantsName)
                    return
                }
                click = .annotation(.relationship(id), edit: event.clickCount == 2)
            } else if let boundary = hitBoundary(worldPoint) {
                let wantsName = boundary.title.isEmpty && selectedAnnotation == boundary.selection && boundary.titleRect.contains(worldPoint)
                click = .annotation(boundary.selection, edit: !additive && (wantsName || event.clickCount == 2))
            } else {
                click = plainClick && event.clickCount == 2 && prior == .blank ? .newTopic : .clear
            }
            let base = additive ? selectedTopics : []
            marquee = Marquee(initial: base, click: click, topics: base)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let current = local(event)
        let dx = current.x - start.x, dy = current.y - start.y
        if pressedFold != nil {
            if hypot(dx, dy) > 8 { didDrag = true }
            return
        }
        let threshold: CGFloat = movingID != nil || imageResize != nil ? 2 : 4
        guard didDrag || hypot(dx, dy) > threshold else { return }
        didDrag = true
        setFoldControl(nil)
        if imageResize != nil {
            updateImageResize(to: current)
            return
        } else if draftPress {
            updateLinkDraft(at: world(current))
            return
        } else if curveDrag != nil {
            updateCurveDrag(at: world(current))
            return
        } else if marquee != nil {
            updateMarquee(from: start, to: current)
            NSCursor.crosshair.set()
        } else if let movingID, let node = scene?.byID[movingID] {
            if draggedNodes.isEmpty { beginTopicDrag(node) }
            updateTopicDrag(at: current)
            if edgePanVelocity(at: current) != .zero { startFrames() }
            return
        } else {
            origin = CGPoint(x: initialOrigin.x + dx, y: initialOrigin.y + dy)
            NSCursor.closedHand.set()
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pointer = local(event)
        let traveled = didDrag || start.map { hypot(pointer.x - $0.x, pointer.y - $0.y) > 4 } == true
        if let id = pressedFold, let start {
            let activate = !didDrag && hypot(pointer.x - start.x, pointer.y - start.y) <= 8
            cancelDrag()
            if activate {
                delegate?.canvasSelected(id)
                delegate?.canvasPerformed(.fold)
            }
        } else if imageResize != nil {
            if traveled { updateImageResize(to: pointer) }
            finishImageResize(commit: traveled)
            cancelDrag()
        } else if draftPress {
            if let target = hit(world(pointer)), target.id != relationStart {
                chooseLinkTopic(target.id)
            }
            cancelDrag()
        } else if let drag = curveDrag {
            if traveled {
                updateCurveDrag(at: world(pointer))
                let controls = curveDrag?.preview ?? drag.preview
                cancelDrag()
                delegate?.canvasShapeRelationship(drag.id, controls: controls)
            } else {
                cancelDrag()
                if drag.editOnClick { delegate?.canvasEditAnnotation(.relationship(drag.id)) }
            }
        } else if let selection = marquee {
            if traveled, let start {
                updateMarquee(from: start, to: pointer)
                let topics = marquee?.topics ?? selection.topics
                cancelDrag()
                delegate?.canvasSelectionChanged(topics, primary: nil)
            } else {
                cancelDrag()
                switch selection.click {
                case .clear:
                    if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty {
                        previousClick = .blank
                    }
                    delegate?.canvasSelectionChanged(selection.initial, primary: nil)
                case .annotation(let annotation, let edit):
                    chooseAnnotation(annotation)
                    if edit { delegate?.canvasEditAnnotation(annotation) }
                case .newTopic:
                    delegate?.canvasCreatedTopic(at: world(pointer))
                }
            }
        } else if didDrag, let movingID, let scene, let source = scene.byID[movingID] {
            updateTopicDrag(at: pointer)
            let destination = dropGuide
            if destination != nil && motionAllowed && scene.nodes.count <= 500 {
                let delta = dragTranslation(for: source, pointer: world(pointer))
                for id in draggedNodes {
                    if let node = scene.byID[id] {
                        releaseRects[id] = layoutRect(node).offsetBy(dx: delta.x, dy: delta.y)
                    }
                }
            }
            cancelDrag()
            switch destination {
            case .insert(let insertion):
                delegate?.canvasMoved(movingID, onto: insertion.target, placement: insertion.placement, rootSide: insertion.rootSide)
            case .float(let position): delegate?.canvasFloated(movingID, to: position)
            case nil: break
            }
            releaseRects.removeAll(keepingCapacity: true)
        } else {
            cancelDrag()
        }
        NSCursor.arrow.set()
        setImageResizeCursor(imageResizeHandle(at: world(pointer))?.corner)
    }

    override func rightMouseDown(with event: NSEvent) {
        previousClick = nil
        viewportMotion = nil
        cancelDrag()
        rightPan = RightPan(start: local(event), origin: origin)
    }

    override func rightMouseDragged(with event: NSEvent) {
        _ = moveRightPan(to: local(event))
    }

    override func rightMouseUp(with event: NSEvent) {
        guard rightPan != nil else { return }
        let point = local(event)
        let moved = moveRightPan(to: point)
        rightPan = nil
        if moved {
            NSCursor.arrow.set()
            if bounds.contains(point) { mouseMoved(with: event) }
        } else if bounds.contains(point), let menu = menu(for: event) {
            menu.popUp(positioning: nil, at: point, in: self)
        }
    }

    private func moveRightPan(to point: CGPoint) -> Bool {
        guard var gesture = rightPan else { return false }
        let dx = point.x - gesture.start.x, dy = point.y - gesture.start.y
        guard gesture.moved || hypot(dx, dy) > 4 else { return false }
        gesture.moved = true
        rightPan = gesture
        origin = CGPoint(x: gesture.origin.x + dx, y: gesture.origin.y + dy)
        setFoldControl(nil)
        if relationStart != nil { updateLinkDraft(at: world(point)) }
        updateEditorFrame()
        needsDisplay = true
        NSCursor.closedHand.set()
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        finishEditing()
        window?.makeFirstResponder(self)
        let point = world(local(event))
        if let node = hit(point) {
            if !selectedTopics.contains(node.id) { delegate?.canvasSelected(node.id) }
            return delegate?.canvasMenu(for: node.id)
        }
        if let (id, _) = hitCurve(point) {
            let annotation = CanvasAnnotation.relationship(id)
            chooseAnnotation(annotation)
            return delegate?.canvasMenu(for: annotation)
        }
        if let annotation = hitBoundary(point) {
            chooseAnnotation(annotation.selection)
            return delegate?.canvasMenu(for: annotation.selection)
        }
        return delegate?.canvasBlankMenu(at: point)
    }

    override func scrollWheel(with event: NSEvent) {
        guard imageResize == nil else { return }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            let exponent = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.012 : 0.075)
            zoomBy(exp(min(1.0, max(-1.0, exponent))), at: local(event), animated: !event.hasPreciseScrollingDeltas)
        } else {
            viewportMotion = nil
            foldControl = nil
            let pointsPerUnit: CGFloat
            if !event.hasPreciseScrollingDeltas {
                pointsPerUnit = 20  // Discrete wheels report lines.
            } else if event.phase.isEmpty && event.momentumPhase.isEmpty {
                pointsPerUnit = 2   // High-resolution wheels can report points without a gesture.
            } else {
                pointsPerUnit = 1   // Trackpad gestures and inertia already report point distances.
            }
            origin.x += event.scrollingDeltaX * pointsPerUnit
            origin.y += event.scrollingDeltaY * pointsPerUnit
            updateEditorFrame()
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) {
        if imageResize == nil { zoomBy(1 + event.magnification, at: local(event)) }
    }

    override func keyDown(with event: NSEvent) {
        previousClick = nil
        if event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        if let selectedAnnotation, [36, 76, 120].contains(event.keyCode) {
            delegate?.canvasEditAnnotation(selectedAnnotation)
            return
        }
        switch event.keyCode {
        case 48: delegate?.canvasPerformed(.child)
        case 36, 76:
            if event.modifierFlags.contains(.shift) { beginEditing(selectedID) }
            else { delegate?.canvasPerformed(.sibling) }
        case 51, 117: delegate?.canvasPerformed(.delete)
        case 120: beginEditing(selectedID)
        case 53:
            cancelDrag()
            endLinking()
            clearImageSelection()
            chooseAnnotation(nil)
            delegate?.canvasZoomChanged(zoom)
        case 49:
            if !event.isARepeat { holdingSpace = true; spacePanned = false }
        case 123: selectNearest(dx: -1, dy: 0)
        case 124: selectNearest(dx: 1, dy: 0)
        case 125: selectNearest(dx: 0, dy: 1)
        case 126: selectNearest(dx: 0, dy: -1)
        default:
            guard !event.modifierFlags.contains(.control), !selectedID.isEmpty,
                  event.characters?.unicodeScalars.contains(where: { !CharacterSet.controlCharacters.contains($0) &&
                      !(0xF700...0xF8FF).contains($0.value) }) == true else {
                super.keyDown(with: event)
                return
            }
            beginEditing(selectedID)
            (field?.currentEditor() as? NSTextView)?.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            let activate = holdingSpace && !spacePanned && !isLinking
            holdingSpace = false
            if activate { beginEditing(selectedID) }
        }
        else { super.keyUp(with: event) }
    }

    override func resignFirstResponder() -> Bool {
        holdingSpace = false
        return super.resignFirstResponder()
    }

    private func selectNearest(dx: CGFloat, dy: CGFloat) {
        guard let scene, let selected = scene.byID[selectedID] else { return }
        var best: (String, CGFloat)?
        for candidate in scene.nodes where candidate.id != selectedID {
            let x = candidate.rect.midX - selected.rect.midX
            let y = candidate.rect.midY - selected.rect.midY
            let projection = x * dx + y * dy
            guard projection > 4 else { continue }
            let score = projection + abs(x * dy - y * dx) * 2.5
            if score < (best?.1 ?? .infinity) { best = (candidate.id, score) }
        }
        if let (id, _) = best { delegate?.canvasSelected(id); reveal(id) }
    }

    @objc func copy(_ sender: Any?) { delegate?.canvasPerformed(.copy) }
    @objc func cut(_ sender: Any?) { delegate?.canvasPerformed(.cut) }
    @objc func paste(_ sender: Any?) { delegate?.canvasPerformed(.paste) }

    override func selectAll(_ sender: Any?) {
        guard let scene else { return }
        delegate?.canvasSelectionChanged(Set(scene.nodes.map(\.id)), primary: selectedID)
    }

    private static func offscreen(_ scene: MapScene, limit: CGFloat, scale preferredScale: CGFloat) throws -> MapCanvas {
        guard !scene.bounds.isNull else { throw MapFileError.invalidWorkbook }
        let extent = scene.bounds.insetBy(dx: -38, dy: -56)
        let scale = min(preferredScale, limit / max(extent.width, extent.height))
        let size = CGSize(width: min(limit, ceil(extent.width * scale)), height: min(limit, ceil(extent.height * scale)))
        let output = MapCanvas(frame: CGRect(origin: .zero, size: size))
        output.committedScene = scene
        output.zoom = scale
        output.origin = CGPoint(x: -extent.minX * scale, y: -extent.minY * scale)
        return output
    }

    static func preview(_ scene: MapScene, selection: Set<String>, appearance: NSAppearance,
                        maxDimension: Int) throws -> (data: Data, width: Int, height: Int) {
        let output = try offscreen(scene, limit: CGFloat(maxDimension), scale: 1.5)
        output.appearance = appearance
        output.selectedTopics = selection
        let width = Int(output.bounds.width), height = Int(output.bounds.height)
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: 0, bitsPerPixel: 0) else { throw MapFileError.oversized }
        image.size = output.bounds.size
        appearance.performAsCurrentDrawingAppearance { output.cacheDisplay(in: output.bounds, to: image) }
        guard let data = image.representation(using: .png, properties: [:]) else { throw MapFileError.invalidWorkbook }
        return (data, width, height)
    }

    func export(_ type: String) throws -> Data {
        guard let scene = committedScene else { throw MapFileError.invalidWorkbook }
        let output = try Self.offscreen(scene, limit: type == "png" ? 6_000 : 12_000, scale: type == "png" ? 1.5 : 1)
        output.appearance = NSAppearance(named: .aqua)
        output.exportMode = true
        if type == "pdf" { return output.dataWithPDF(inside: output.bounds) }
        guard let image = output.bitmapImageRepForCachingDisplay(in: output.bounds) else { throw MapFileError.oversized }
        output.cacheDisplay(in: output.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { throw MapFileError.invalidWorkbook }
        return data
    }
}
