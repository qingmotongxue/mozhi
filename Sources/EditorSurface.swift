import AppKit

func editorLabel(_ text: String = "", size: CGFloat = 12, weight: NSFont.Weight = .regular,
                 color: NSColor = MapColors.ink) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    return label
}

final class EditorButton: NSButton {
    var opensOnDoubleClick = false
    var doubleClickAction: Selector?
    private var tracking: NSTrackingArea?
    private var active = false
    private var baseTitle: String
    private let primary: Bool

    init(_ title: String, icon: String? = nil, help: String, primary: Bool = false) {
        self.baseTitle = title
        self.primary = primary
        super.init(frame: .zero)
        bezelStyle = .regularSquare
        isBordered = false
        focusRingType = .default
        wantsLayer = true
        layer?.cornerRadius = 6
        font = .systemFont(ofSize: 12, weight: .medium)
        if let icon {
            image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12.5, weight: .semibold))
            imagePosition = title.isEmpty ? .imageOnly : .imageLeft
            imageHugsTitle = true
        }
        setAccessibilityLabel(help)
        toolTip = help
        updateLook(hover: false)
    }

    required init?(coder: NSCoder) { nil }

    func caption(_ text: String) {
        guard baseTitle != text else { return }
        baseTitle = text
        updateLook(hover: false)
    }
    func activate(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        updateLook(hover: false)
    }

    func setIcon(_ icon: String, help: String) {
        image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .semibold))
        toolTip = help
        setAccessibilityLabel(help)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLook(hover: false)
    }

    private func updateLook(hover: Bool) {
        let foreground = primary ? NSColor.white : MapColors.ink
        contentTintColor = foreground
        attributedTitle = NSAttributedString(string: baseTitle, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: primary || active ? .semibold : .medium),
            .foregroundColor: foreground
        ])
        if baseTitle.isEmpty && image != nil { imagePosition = .imageOnly }
        let color = primary ? (hover ? MapColors.root : MapColors.primaryButton)
            : (active ? MapColors.selected : (hover ? MapColors.line : .clear))
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = color.cgColor }
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { updateLook(hover: true) } }
    override func mouseExited(with event: NSEvent) { updateLook(hover: false) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let doubleClickAction {
            sendAction(doubleClickAction, to: target)
            return
        }
        if opensOnDoubleClick && event.clickCount < 2 { return }
        super.mouseDown(with: event)
    }
}

class EditorPlane: NSView {
    var fill: NSColor { didSet { updateFill() } }
    override var isFlipped: Bool { true }

    init(color: NSColor = .clear) {
        fill = color
        super.init(frame: .zero)
        wantsLayer = true
        updateFill()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }

    private func updateFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = fill.cgColor }
    }
}

private final class EditorToolbar: EditorPlane {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

private final class ClipboardFeedback: EditorPlane {
    private let caption = editorLabel(size: 12, weight: .medium)
    private let symbol = NSImageView()

    var message: String { caption.stringValue }
    var displaySize: CGSize {
        let textWidth = max(caption.intrinsicContentSize.width, caption.attributedStringValue.size().width)
        return CGSize(width: 50 + ceil(textWidth), height: 30)
    }

    init() {
        super.init(color: MapColors.control)
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        updateBorder()
        addSubview(symbol)
        addSubview(caption)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ message: String, copied: Bool) {
        caption.stringValue = message
        symbol.image = NSImage(systemSymbolName: copied ? "checkmark.circle.fill" : "exclamationmark.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        symbol.contentTintColor = copied ? MapColors.accent : MapColors.ink
        isHidden = false
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    override func layout() {
        super.layout()
        symbol.frame = CGRect(x: 9, y: bounds.midY - 7, width: 14, height: 14)
        let labelHeight = ceil(caption.intrinsicContentSize.height)
        caption.frame = CGRect(x: 29, y: floor(bounds.midY - labelHeight / 2),
                               width: max(0, bounds.width - 38), height: labelHeight)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = MapColors.line.cgColor }
    }
}

final class LayoutPickerView: EditorPlane {
    init(selected: MapLayout, target: AnyObject, action: Selector) {
        super.init(color: MapColors.chrome)
        let rows = (MapLayout.allCases.count + 1) / 2
        frame.size = CGSize(width: 248, height: rows * 76 + 15)
        for (index, layout) in MapLayout.allCases.enumerated() {
            let option = LayoutChoiceButton(layout: layout, chosen: layout == selected)
            option.target = target
            option.action = action
            let lastUnpaired = index == MapLayout.allCases.count - 1 && index.isMultiple(of: 2)
            option.frame = CGRect(x: 10 + (index % 2) * 118, y: 10 + (index / 2) * 76,
                                  width: lastUnpaired ? 228 : 110, height: 71)
            addSubview(option)
        }
    }

    required init?(coder: NSCoder) { nil }
}

final class LayoutChoiceButton: NSButton {
    let mapLayout: MapLayout
    private let chosen: Bool
    private var hover = false
    private var area: NSTrackingArea?

    init(layout: MapLayout, chosen: Bool) {
        mapLayout = layout
        self.chosen = chosen
        super.init(frame: .zero)
        setButtonType(.momentaryPushIn)
        isBordered = false
        title = ""
        setAccessibilityLabel(layout.title)
        if chosen { setAccessibilityValue("当前布局") }
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        area = next
        addTrackingArea(next)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        (chosen || isHighlighted ? MapColors.selected : (hover ? MapColors.sidebar : MapColors.chrome)).setFill()
        card.fill()
        (chosen ? MapColors.accent : MapColors.line).setStroke()
        card.lineWidth = chosen ? 1.3 : 1
        card.stroke()

        let parent: CGPoint
        let leaves: [CGPoint]
        switch mapLayout {
        case .balanced:
            parent = CGPoint(x: 55, y: 26)
            leaves = [CGPoint(x: 25, y: 15), CGPoint(x: 25, y: 36), CGPoint(x: 85, y: 15), CGPoint(x: 85, y: 36)]
        case .right:
            parent = CGPoint(x: 30, y: 26)
            leaves = [CGPoint(x: 78, y: 13), CGPoint(x: 78, y: 26), CGPoint(x: 78, y: 39)]
        case .left:
            parent = CGPoint(x: 80, y: 26)
            leaves = [CGPoint(x: 32, y: 13), CGPoint(x: 32, y: 26), CGPoint(x: 32, y: 39)]
        case .down:
            parent = CGPoint(x: 55, y: 15)
            leaves = [CGPoint(x: 29, y: 38), CGPoint(x: 55, y: 38), CGPoint(x: 81, y: 38)]
        case .timeline:
            let middle = bounds.midX
            parent = CGPoint(x: middle - 39, y: 26)
            leaves = [CGPoint(x: middle - 12, y: 26), CGPoint(x: middle + 13, y: 26),
                      CGPoint(x: middle + 39, y: 26), CGPoint(x: middle - 12, y: 13), CGPoint(x: middle + 13, y: 13)]
        }
        let branches = NSBezierPath()
        branches.lineWidth = 1.2
        if mapLayout == .timeline {
            branches.move(to: parent)
            branches.line(to: leaves[2])
            branches.move(to: leaves[0])
            branches.line(to: leaves[3])
            branches.move(to: leaves[1])
            branches.line(to: leaves[4])
        } else {
            for leaf in leaves {
                branches.move(to: parent)
                if mapLayout == .down {
                    let midY = (parent.y + leaf.y) / 2
                    branches.curve(to: leaf, controlPoint1: CGPoint(x: parent.x, y: midY),
                                   controlPoint2: CGPoint(x: leaf.x, y: midY))
                } else {
                    let midX = (parent.x + leaf.x) / 2
                    branches.curve(to: leaf, controlPoint1: CGPoint(x: midX, y: parent.y),
                                   controlPoint2: CGPoint(x: midX, y: leaf.y))
                }
            }
        }
        MapColors.branch[0].setStroke()
        branches.stroke()
        MapColors.accent.setFill()
        NSBezierPath(roundedRect: CGRect(x: parent.x - 8, y: parent.y - 4, width: 16, height: 8),
                     xRadius: 2.5, yRadius: 2.5).fill()
        for leaf in leaves {
            let box = NSBezierPath(roundedRect: CGRect(x: leaf.x - 5, y: leaf.y - 2.7, width: 10, height: 5.4),
                                   xRadius: 2, yRadius: 2)
            MapColors.chrome.setFill()
            box.fill()
            MapColors.branch[0].setStroke()
            box.stroke()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        (mapLayout.title as NSString).draw(in: CGRect(x: 4, y: 51, width: bounds.width - 8, height: 15),
                                          withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: chosen ? .semibold : .medium),
                                                           .paragraphStyle: paragraph, .foregroundColor: MapColors.ink])
    }
}

final class OutlineSelectionRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        MapColors.selected.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 7, dy: 1.5), xRadius: 6, yRadius: 6).fill()
    }
}

final class OutlineTable: NSTableView {
    var handleShortcut: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if handleShortcut?(event) != true { super.keyDown(with: event) }
    }
}

final class OutlineTopicCell: NSTableCellView {
    private let marker = NSImageView()
    let heading = editorLabel()
    private var markerX: CGFloat = 15
    private var reading = false
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("topic")
        addSubview(marker)
        addSubview(heading)
        textField = heading
        marker.imageScaling = .scaleProportionallyDown
    }

    required init?(coder: NSCoder) { nil }

    static func markerX(depth: Int, reading: Bool) -> CGFloat {
        reading ? 16 + 19 * CGFloat(min(20, depth)) : 15 + 13 * CGFloat(min(6, depth))
    }

    private static func titleFont(depth: Int, reading: Bool) -> NSFont {
        let size: CGFloat = reading ? (depth == 0 ? 25 : 14) : 12
        return .systemFont(ofSize: size, weight: depth <= 1 ? .semibold : .regular)
    }

    static func rowHeight(title: String, depth: Int, width: CGFloat) -> CGFloat {
        let font = titleFont(depth: depth, reading: true)
        let column = max(20, width - markerX(depth: depth, reading: true) - 31)
        let size = (title as NSString).boundingRect(with: CGSize(width: column, height: CGFloat.greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return max(depth == 0 ? 55 : 34, ceil(size.height) + 14)
    }

    func show(title: String, depth: Int, childCount: Int, folded: Bool, reading: Bool) {
        self.reading = reading
        markerX = Self.markerX(depth: depth, reading: reading)
        heading.stringValue = reading ? title : title.components(separatedBy: .newlines).joined(separator: " ")
        heading.font = Self.titleFont(depth: depth, reading: reading)
        heading.cell?.usesSingleLineMode = !reading
        heading.cell?.wraps = reading
        heading.maximumNumberOfLines = reading ? 0 : 1
        heading.lineBreakMode = reading ? .byWordWrapping : .byTruncatingTail
        let symbol: String
        if depth == 0 && (!reading || childCount == 0) { symbol = "circle.inset.filled" }
        else if childCount > 0 { symbol = folded ? "chevron.right" : "chevron.down" }
        else { symbol = "circle.fill" }
        marker.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: childCount == 0 && depth > 0 ? 4.5 : (reading ? 10 : 8), weight: .semibold))
        marker.contentTintColor = depth == 0 ? MapColors.accent : MapColors.secondary
        setAccessibilityLabel(heading.stringValue)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let labelX = markerX + 17
        if reading {
            let markerY: CGFloat = (heading.font?.pointSize ?? 14) > 20 ? 17 : 10
            marker.frame = CGRect(x: markerX, y: markerY, width: 12, height: 12)
            heading.frame = CGRect(x: labelX, y: 7, width: max(20, bounds.width - labelX - 14), height: max(16, bounds.height - 14))
        } else {
            marker.frame = CGRect(x: markerX, y: bounds.midY - 6, width: 12, height: 12)
            heading.frame = CGRect(x: labelX, y: bounds.midY - 8, width: max(20, bounds.width - labelX - 11), height: 16)
        }
    }
}

final class TopicInfoFields: EditorPlane {
    static let panelHeight: CGFloat = 168
    let note = NSTextView()
    let labels = NSTextField()
    let link = NSTextField()
    let apply = EditorButton("应用", help: "应用主题资料", primary: true)
    let cancel = EditorButton("取消", help: "取消编辑主题资料")
    private let title: NSTextField
    private let divider = EditorPlane(color: MapColors.line)
    private let noteLabel = editorLabel("备注", size: 11, weight: .semibold)
    private let labelsLabel = editorLabel("标签", size: 11, weight: .semibold)
    private let linkLabel = editorLabel("链接", size: 11, weight: .semibold)
    private let noteScroll = NSScrollView()

    init(topic: MapObject) {
        title = editorLabel(topic.displayTitle, size: 14, weight: .semibold)
        super.init(color: MapColors.chrome)
        noteScroll.hasVerticalScroller = true
        noteScroll.borderType = .bezelBorder
        noteScroll.documentView = note
        note.isRichText = false
        note.allowsUndo = true
        note.isVerticallyResizable = true
        note.isHorizontallyResizable = false
        note.textContainer?.widthTracksTextView = true
        note.autoresizingMask = [.width]
        note.font = .systemFont(ofSize: 12)
        note.backgroundColor = MapColors.control
        note.textColor = MapColors.ink
        note.textContainerInset = CGSize(width: 5, height: 6)
        note.setAccessibilityLabel("备注")
        note.isAutomaticQuoteSubstitutionEnabled = false
        note.string = topic.noteText
        labels.placeholderString = "用逗号或顿号分隔"
        labels.setAccessibilityLabel("标签")
        labels.stringValue = topic.labels.joined(separator: "、")
        link.placeholderString = "https://"
        link.setAccessibilityLabel("链接")
        link.stringValue = topic.link
        for field in [labels, link] {
            field.font = .systemFont(ofSize: 12)
            field.isBezeled = true
            field.bezelStyle = .roundedBezel
        }
        [divider, title, noteLabel, noteScroll, labelsLabel, labels, linkLabel, link, cancel, apply]
            .forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let width = bounds.width
        let left = floor((width - 60) * 0.56)
        let rightX = left + 40, right = width - rightX - 20
        divider.frame = CGRect(x: 0, y: 0, width: width, height: 1)
        title.frame = CGRect(x: 20, y: 14, width: max(0, width - 174), height: 21)
        cancel.frame = CGRect(x: width - 148, y: 8, width: 60, height: 28)
        apply.frame = CGRect(x: width - 80, y: 8, width: 60, height: 28)
        noteLabel.frame = CGRect(x: 20, y: 45, width: left, height: 15)
        noteScroll.frame = CGRect(x: 20, y: 64, width: left, height: bounds.height - 80)
        note.frame.size.width = noteScroll.contentSize.width
        labelsLabel.frame = CGRect(x: rightX, y: 45, width: right, height: 15)
        labels.frame = CGRect(x: rightX, y: 64, width: right, height: 25)
        linkLabel.frame = CGRect(x: rightX, y: 103, width: right, height: 15)
        link.frame = CGRect(x: rightX, y: 122, width: right, height: 25)
    }
}

private final class SheetTabScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard let documentView, documentView.frame.width > contentView.bounds.width,
              abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else {
            super.scrollWheel(with: event)
            return
        }
        let distance = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : horizontalLineScroll)
        var visible = contentView.bounds
        visible.origin.x -= distance
        contentView.scroll(to: contentView.constrainBoundsRect(visible).origin)
        reflectScrolledClipView(contentView)
    }
}

final class EditorSurface: EditorPlane {
    let canvas = MapCanvas()
    let outline = OutlineTable()
    let search = NSSearchField()
    let outlineTab = EditorButton("大纲", icon: "list.bullet.indent", help: "显示当前导图的大纲")
    let outlineCount = editorLabel("", size: 11, color: MapColors.secondary)
    let sidebar = EditorPlane(color: MapColors.sidebar)
    private let toolbar = EditorToolbar(color: MapColors.chrome)
    let footer = EditorPlane(color: MapColors.chrome)
    let documentName = EditorButton("未命名", help: "双击文件名进行命名或重命名")
    let documentNameField = NSTextField()
    let newFile = EditorButton("", icon: "plus.rectangle", help: "新建文档 ⌘N")
    let recentFiles = EditorButton("最近打开", icon: "clock", help: "最近打开 ⇧⌘O")
    let openFile = EditorButton("", icon: "folder", help: "打开 .xmind ⌘O")
    let child = EditorButton("子主题", icon: "plus", help: "添加子主题 Tab", primary: true)
    let sibling = EditorButton("同级主题", icon: "arrow.turn.down.right", help: "添加同级主题 Return")
    let relation = EditorButton("关联", icon: "point.topleft.down.to.point.bottomright.curvepath", help: "添加关联线")
    let summary = EditorButton("概要", icon: "curlybraces", help: "为选中的分支添加概要")
    let boundary = EditorButton("外框", icon: "rectangle.dashed", help: "为选中的分支添加外框")
    let insertContent = EditorButton("插入", icon: "paperclip", help: "插入图片或文件")
    let layoutChoice = EditorButton("", icon: "rectangle.3.group", help: "更改导图布局")
    let toggleOutline = EditorButton("", icon: "sidebar.left", help: "显示或隐藏侧栏")
    let toggleOutlineView = EditorButton("", icon: "list.bullet", help: "切换到大纲视图 ⌘3")
    let toggleAppearance = EditorButton("", icon: "moon", help: "开启夜间模式")
    let aiConnection: EditorButton = {
        let button = EditorButton("", help: "AI 连接 · 本地 MCP")
        button.image = EditorSurface.connectionIcon
        button.imagePosition = .imageOnly
        return button
    }()
    let share = EditorButton("", icon: "square.and.arrow.up", help: "分享 · 保存与导出")
    let tabPlus = EditorButton("", icon: "plus", help: "新增画布")
    private let tabScroll = SheetTabScrollView()
    private let tabRow = EditorPlane()
    let tabNameField = NSTextField()
    let zoomOut = EditorButton("", icon: "minus", help: "缩小")
    let zoomIn = EditorButton("", icon: "plus", help: "放大")
    let zoomLabel = editorLabel("100%", size: 11, weight: .medium, color: MapColors.secondary)
    let fit = EditorButton("", icon: "arrow.up.left.and.arrow.down.right", help: "适应画布 ⌘0")
    let status = editorLabel("", size: 11, color: MapColors.secondary)
    var tabButtons: [EditorButton] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            tabButtons.forEach { tabRow.addSubview($0) }
            selectedTabIndex = nil
            needsLayout = true
        }
    }
    private var selectedTabIndex: Int?
    private var renamingTabIndex: Int?
    private var revealTabOnLayout = false
    var topicInfoFields: TopicInfoFields? {
        didSet {
            oldValue?.removeFromSuperview()
            if let topicInfoFields { addSubview(topicInfoFields) }
            needsLayout = true
        }
    }
    var recentSidebar: RecentSidebar? {
        didSet {
            oldValue?.removeFromSuperview()
            if let recentSidebar { sidebar.addSubview(recentSidebar) }
            needsLayout = true
        }
    }
    var recentSelected = false { didSet { needsLayout = true } }
    var showsRecents: Bool { outlineVisible && recentSelected }
    var outlineVisible = true { didSet { needsLayout = true } }
    var isOutlineMode = false {
        didSet {
            sidebar.fill = isOutlineMode ? MapColors.paper : MapColors.sidebar
            toggleOutlineView.setIcon(isOutlineMode ? "rectangle.3.group" : "list.bullet",
                                      help: isOutlineMode ? "切换到导图视图 ⌘3" : "切换到大纲视图 ⌘3")
            toggleOutlineView.activate(isOutlineMode)
            outline.setAccessibilityLabel(isOutlineMode ? "大纲视图" : "主题大纲")
            needsLayout = true
        }
    }
    var editingSurface: NSView { isOutlineMode ? outline : canvas }
    private let scroll = NSScrollView()
    private let topRule = EditorPlane(color: MapColors.line)
    private let bottomRule = EditorPlane(color: MapColors.line)
    private let sideRule = EditorPlane(color: MapColors.line)
    private let toolbarRule = EditorPlane(color: MapColors.line)
    private let clipboardFeedback = ClipboardFeedback()
    private var clipboardFeedbackTimer: Timer?

    private static let connectionIcon: NSImage = {
        let icon = NSImage(size: CGSize(width: 17, height: 17), flipped: true) { _ in
            let path = NSBezierPath(roundedRect: CGRect(x: 3.5, y: 3.8, width: 10, height: 9.4), xRadius: 2, yRadius: 2)
            let strokes = [
                [CGPoint(x: 1.3, y: 6.4), CGPoint(x: 3.5, y: 6.4)],
                [CGPoint(x: 1.3, y: 10.6), CGPoint(x: 3.5, y: 10.6)],
                [CGPoint(x: 13.5, y: 6.4), CGPoint(x: 15.7, y: 6.4)],
                [CGPoint(x: 13.5, y: 10.6), CGPoint(x: 15.7, y: 10.6)],
                [CGPoint(x: 8.5, y: 1.8), CGPoint(x: 8.5, y: 3.8)],
                [CGPoint(x: 8.5, y: 13.2), CGPoint(x: 8.5, y: 15.2)],
                [CGPoint(x: 7.2, y: 6.6), CGPoint(x: 5.7, y: 8.5), CGPoint(x: 7.2, y: 10.4)],
                [CGPoint(x: 9.8, y: 6.6), CGPoint(x: 11.3, y: 8.5), CGPoint(x: 9.8, y: 10.4)]
            ]
            for stroke in strokes {
                path.move(to: stroke[0])
                stroke.dropFirst().forEach { path.line(to: $0) }
            }
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = 1.25
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        icon.isTemplate = true
        return icon
    }()

    init() {
        super.init(color: MapColors.chrome)
        [canvas, sidebar, toolbar, footer, topRule, bottomRule, sideRule, clipboardFeedback].forEach { addSubview($0) }
        [documentName, documentNameField, newFile, openFile, toolbarRule, child, sibling, summary, boundary, relation, insertContent,
         layoutChoice, toggleOutline, toggleOutlineView, toggleAppearance, aiConnection, share].forEach { toolbar.addSubview($0) }
        [outlineTab, recentFiles, outlineCount, search, scroll].forEach { sidebar.addSubview($0) }
        [tabScroll, tabPlus, zoomOut, zoomLabel, zoomIn, fit, status].forEach { footer.addSubview($0) }
        tabScroll.drawsBackground = false
        tabScroll.hasHorizontalScroller = true
        tabScroll.scrollerStyle = .overlay
        tabScroll.autohidesScrollers = true
        tabScroll.horizontalScroller?.controlSize = .small
        tabScroll.verticalScrollElasticity = .none
        tabScroll.documentView = tabRow
        tabScroll.setAccessibilityLabel("子画布")
        tabRow.addSubview(tabNameField)
        documentName.opensOnDoubleClick = true
        documentName.alignment = .center
        documentName.cell?.lineBreakMode = .byTruncatingTail
        documentNameField.isHidden = true
        documentNameField.font = .systemFont(ofSize: 12, weight: .medium)
        documentNameField.alignment = .center
        documentNameField.isBezeled = true
        documentNameField.bezelStyle = .roundedBezel
        documentNameField.textColor = MapColors.ink
        documentNameField.placeholderString = "未命名"
        documentNameField.cell?.isScrollable = true
        documentNameField.cell?.usesSingleLineMode = true
        documentNameField.setAccessibilityLabel("文件名")
        tabNameField.font = .systemFont(ofSize: 12, weight: .medium)
        tabNameField.alignment = .center
        tabNameField.isBezeled = true
        tabNameField.bezelStyle = .roundedBezel
        tabNameField.cell?.isScrollable = true
        tabNameField.cell?.usesSingleLineMode = true
        tabNameField.placeholderString = "未命名画布"
        tabNameField.setAccessibilityLabel("画布名称")
        tabNameField.isHidden = true
        zoomLabel.alignment = .center
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        outlineTab.setAccessibilityLabel("大纲")
        recentFiles.setAccessibilityLabel("最近打开")
        outlineCount.alignment = .right
        search.placeholderString = "查找主题"
        search.sendsSearchStringImmediately = true
        search.setAccessibilityLabel("在当前画布查找主题")
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        outline.backgroundColor = .clear
        outline.autoresizingMask = [.width]
        outline.headerView = nil
        outline.allowsMultipleSelection = true
        outline.rowHeight = 26
        outline.intercellSpacing = .zero
        outline.style = .plain
        outline.selectionHighlightStyle = .regular
        outline.setAccessibilityLabel("主题大纲")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("outline"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        updateAppearanceButton()
    }

    required init?(coder: NSCoder) { nil }

    deinit { clipboardFeedbackTimer?.invalidate() }

    func showClipboardFeedback(_ message: String, copied: Bool) {
        clipboardFeedbackTimer?.invalidate()
        clipboardFeedback.show(message, copied: copied)
        layoutClipboardFeedback()
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
        let timer = Timer(timeInterval: 2.3, repeats: false) { [weak self] _ in
            self?.clipboardFeedback.isHidden = true
            self?.clipboardFeedbackTimer = nil
        }
        clipboardFeedbackTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func layoutClipboardFeedback() {
        guard !clipboardFeedback.isHidden else { return }
        let size = clipboardFeedback.displaySize
        let center = aiConnection.convert(CGPoint(x: aiConnection.bounds.midX, y: 0), to: self).x
        let x = min(max(10, center - size.width / 2), max(10, bounds.width - size.width - 10))
        clipboardFeedback.frame = CGRect(origin: CGPoint(x: floor(x), y: toolbar.frame.maxY + 8), size: size)
    }

    #if MOZHI_VERIFY
    var activeClipboardFeedback: (message: String, frame: CGRect)? {
        clipboardFeedback.isHidden ? nil : (clipboardFeedback.message, clipboardFeedback.frame)
    }
    #endif

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceButton()
    }

    private func updateAppearanceButton() {
        let night = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        toggleAppearance.setIcon(night ? "sun.max" : "moon", help: night ? "切换到浅色模式" : "开启夜间模式")
    }

    func isBlankToolbar(at windowPoint: CGPoint) -> Bool {
        let point = convert(windowPoint, from: nil)
        guard let hit = toolbar.hitTest(point) else { return false }
        return hit === toolbar || hit === toolbarRule
    }

    func setDocumentName(_ name: String) {
        documentName.caption(name)
        documentName.setAccessibilityLabel(name)
        documentName.setAccessibilityHelp("双击命名或重命名文件")
        documentName.toolTip = name + " · 双击命名或重命名"
        needsLayout = true
    }

    func showDocumentNameField(_ name: String) {
        documentNameField.stringValue = name
        documentNameField.isHidden = false
        documentName.isHidden = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        documentNameField.selectText(nil)
    }

    func hideDocumentNameField() {
        documentNameField.isHidden = true
        documentName.isHidden = false
        needsLayout = true
    }

    func selectTab(at index: Int) {
        guard selectedTabIndex != index else { return }
        selectedTabIndex = index
        for (i, button) in tabButtons.enumerated() {
            button.activate(i == index)
            button.setAccessibilityValue(i == index ? 1 : 0)
        }
        revealTabOnLayout = true
        needsLayout = true
    }

    func showTabNameField(at index: Int, name: String) {
        renamingTabIndex = index
        revealTabOnLayout = true
        tabNameField.stringValue = name
        tabNameField.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        tabNameField.selectText(nil)
    }

    func hideTabNameField() {
        renamingTabIndex = nil
        tabNameField.isHidden = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let toolHeight: CGFloat = 42, footHeight: CGFloat = 42
        let infoHeight = topicInfoFields == nil ? 0 : TopicInfoFields.panelHeight
        let body = max(0, h - toolHeight - footHeight - infoHeight)
        let left: CGFloat = outlineVisible ? 219 : 0
        toolbar.frame = CGRect(x: 0, y: 0, width: w, height: toolHeight)
        footer.frame = CGRect(x: 0, y: h - footHeight, width: w, height: footHeight)
        topRule.frame = CGRect(x: 0, y: toolHeight - 1, width: w, height: 1)
        bottomRule.frame = CGRect(x: 0, y: h - footHeight, width: w, height: 1)
        sidebar.isHidden = !outlineVisible && !isOutlineMode
        sidebar.frame = CGRect(x: 0, y: toolHeight, width: isOutlineMode ? w : left, height: body)
        canvas.isHidden = isOutlineMode
        canvas.frame = CGRect(x: left, y: toolHeight, width: max(0, w - left), height: body)
        sideRule.isHidden = !outlineVisible || (isOutlineMode && !showsRecents)
        sideRule.frame = CGRect(x: left - 1, y: toolHeight, width: 1, height: body)
        topicInfoFields?.frame = CGRect(x: 0, y: toolHeight + body, width: w, height: infoHeight)

        layoutToolbar(width: w)
        layoutClipboardFeedback()
        layoutOutline(width: w, height: body, sidebarWidth: left)

        layoutFooter(width: w, height: footHeight)
    }

    private func layoutFooter(width w: CGFloat, height: CGFloat) {
        var x: CGFloat = 0
        for (index, button) in tabButtons.enumerated() {
            let editing = index == renamingTabIndex
            let width = max(editing ? 152 : 63, min(184, ceil(button.attributedTitle.size().width) + 20))
            button.frame = CGRect(x: x, y: 7, width: width, height: 28)
            button.isHidden = editing
            if editing { tabNameField.frame = button.frame.insetBy(dx: 0, dy: 2) }
            x = button.frame.maxX + 4
        }
        let controlsStart = isOutlineMode ? w - 13 : w - 164
        let rowWidth = max(0, x - 4)
        let statusSpace = status.stringValue.isEmpty ? 0 : min(ceil(status.intrinsicContentSize.width) + 9, w * 0.3)
        let stripWidth = min(rowWidth, max(0, controlsStart - 13 - 34 - statusSpace))
        let resized = stripWidth != tabScroll.frame.width
        tabScroll.frame = CGRect(x: 13, y: 0, width: stripWidth, height: height)
        tabRow.setFrameSize(CGSize(width: rowWidth, height: tabScroll.contentSize.height))
        if resized || revealTabOnLayout {
            if let index = renamingTabIndex ?? selectedTabIndex, tabButtons.indices.contains(index) {
                tabRow.scrollToVisible(tabButtons[index].frame)
            }
            revealTabOnLayout = false
        }
        x = tabScroll.frame.maxX + 4
        tabPlus.frame = CGRect(x: x, y: 7, width: 30, height: 28)
        let statusX = tabPlus.frame.maxX + 9
        status.frame = CGRect(x: statusX, y: 13, width: max(0, controlsStart - statusX), height: 17)
        status.isHidden = status.stringValue.isEmpty || status.frame.width < 1
        [zoomOut, zoomLabel, zoomIn, fit].forEach { $0.isHidden = isOutlineMode }
        zoomOut.frame = CGRect(x: w - 156, y: 7, width: 29, height: 28)
        zoomLabel.frame = CGRect(x: w - 126, y: 14, width: 47, height: 16)
        zoomIn.frame = CGRect(x: w - 79, y: 7, width: 29, height: 28)
        fit.frame = CGRect(x: w - 43, y: 7, width: 29, height: 28)
    }

    private func layoutOutline(width: CGFloat, height: CGFloat, sidebarWidth: CGFloat) {
        outlineTab.frame = CGRect(x: 9, y: 9, width: 56, height: 27)
        recentFiles.frame = CGRect(x: 68, y: 9, width: 83, height: 27)
        outlineTab.activate(!showsRecents)
        recentFiles.activate(showsRecents)
        outlineTab.setAccessibilityValue(showsRecents ? 0 : 1)
        recentFiles.setAccessibilityValue(showsRecents ? 1 : 0)
        recentSidebar?.isHidden = !showsRecents
        if showsRecents {
            recentSidebar?.frame = CGRect(x: 0, y: 45, width: sidebarWidth - 1, height: max(0, height - 45))
        }
        recentSidebar?.setPresented(showsRecents)
        let showTopics = isOutlineMode || !showsRecents
        search.isHidden = !showTopics
        scroll.isHidden = !showTopics
        outlineCount.isHidden = !showTopics
        guard showTopics else { return }
        if isOutlineMode {
            let left = showsRecents ? sidebarWidth : 0
            let readingWidth = max(1, min(760, width - left - 60))
            let leading = left + (width - left - readingWidth) / 2
            search.frame = CGRect(x: max(167, leading + 16), y: 11, width: 224, height: 27)
            outlineCount.frame = CGRect(x: leading + readingWidth - 128, y: 16, width: 112, height: 17)
            scroll.frame = CGRect(x: leading, y: 53, width: readingWidth, height: max(0, height - 61))
        } else {
            outlineCount.frame = CGRect(x: 150, y: 16, width: 63, height: 16)
            search.frame = CGRect(x: 12, y: 45, width: 194, height: 26)
            scroll.frame = CGRect(x: 0, y: 80, width: max(0, sidebarWidth - 1), height: max(0, height - 88))
        }
        let tableWidth = max(1, scroll.contentSize.width)
        let rowCount = outline.numberOfRows
        if outline.tableColumns.first?.width != tableWidth {
            outline.tableColumns.first?.width = tableWidth
            outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rowCount))
        }
        let contentBottom = rowCount == 0 ? 0 : outline.rect(ofRow: rowCount - 1).maxY
        outline.setFrameSize(CGSize(width: tableWidth, height: max(scroll.contentSize.height, contentBottom)))
    }

    private func layoutToolbar(width: CGFloat) {
        let compact = width < 940
        let top: CGFloat = 5, height: CGFloat = 28, gap: CGFloat = 4
        let iconWidth: CGFloat = 28
        let rightButtons = (isOutlineMode ? [] : [layoutChoice, toggleOutline]) + [toggleOutlineView, toggleAppearance, aiConnection, share]
        let rightStart = width - 10 - CGFloat(rightButtons.count) * (iconWidth + gap) + gap
        let actionWidth: CGFloat = compact ? 50 : 61
        let insertWidth: CGFloat = compact ? 28 : 60
        insertContent.caption(compact ? "" : "插入")
        insertContent.imagePosition = compact ? .imageOnly : .imageLeft
        let topicActions: [(EditorButton, CGFloat)] = [
            (child, compact ? 71 : 79), (sibling, compact ? 76 : 86),
            (summary, actionWidth), (boundary, actionWidth), (relation, actionWidth)
        ]
        let actions = (isOutlineMode ? Array(topicActions.prefix(2)) : topicActions) + [(insertContent, insertWidth)]
        let actionSpan = actions.reduce(CGFloat(actions.count - 1) * gap) { $0 + $1.1 }
        [summary, boundary, relation, layoutChoice, toggleOutline].forEach { $0.isHidden = isOutlineMode }
        let titleLeft: CGFloat = 80
        let fileButtons = [newFile, openFile]
        let fileButtonStep: CGFloat = compact ? 27 : 30
        let titleRoom = rightStart - actionSpan - titleLeft - CGFloat(fileButtons.count) * fileButtonStep - 22
        let titleRoomNeeded: CGFloat = documentNameField.isHidden ? 55 : 150
        let titleWidth = min(210, max(55, min(titleRoom, max(titleRoomNeeded, documentName.intrinsicContentSize.width + 9))))
        documentName.frame = CGRect(x: titleLeft, y: top, width: titleWidth, height: height)
        documentNameField.frame = documentName.frame.insetBy(dx: 0, dy: 2)
        var x = documentName.frame.maxX + 6
        for button in fileButtons {
            button.frame = CGRect(x: x, y: top, width: fileButtonStep - 2, height: height)
            x += fileButtonStep
        }
        toolbarRule.frame = CGRect(x: x + 1, y: top + 4, width: 1, height: height - 8)
        x = max(x + 8, min((width - actionSpan) / 2, rightStart - actionSpan - 8))
        for (button, buttonWidth) in actions {
            button.frame = CGRect(x: x, y: top, width: buttonWidth, height: height)
            x += buttonWidth + gap
        }
        for (index, button) in rightButtons.enumerated() {
            button.frame = CGRect(x: rightStart + CGFloat(index) * (iconWidth + gap), y: top,
                                  width: iconWidth, height: height)
        }
    }
}
