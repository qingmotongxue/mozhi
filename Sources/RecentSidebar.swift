import AppKit

private final class RecentCard: NSButton {
    let preview = NSImageView()
    private let paper = EditorPlane(color: MapColors.paper)
    private let titleLabel = editorLabel(size: 12, weight: .semibold)
    private let folderLabel = editorLabel(size: 11, color: MapColors.secondary)
    private let check = NSImageView()
    private var current = false
    private var tracking: NSTrackingArea?
    private var hovered = false
    var chosen = false { didSet { updateBorder() } }
    var file: RecentFile?
    var job: Operation?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        focusRingType = .exterior
        paper.layer?.cornerRadius = 7
        paper.layer?.masksToBounds = true
        preview.imageScaling = .scaleProportionallyUpOrDown
        paper.addSubview(preview)
        folderLabel.lineBreakMode = .byTruncatingHead
        check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        check.contentTintColor = MapColors.accent
        check.setAccessibilityElement(false)
        [paper, titleLabel, folderLabel, check].forEach { addSubview($0) }
        updateBorder()
    }
    required init?(coder: NSCoder) { nil }

    func configure(_ file: RecentFile, thumbnails: RecentThumbnails, appearance: NSAppearance) {
        job?.cancel()
        self.file = file
        titleLabel.stringValue = file.name
        folderLabel.stringValue = file.url.deletingLastPathComponent().lastPathComponent
        toolTip = file.url.path
        setAccessibilityLabel(file.name)
        setAccessibilityHelp("打开导图。\(file.folder)")
        preview.imageScaling = .scaleNone
        preview.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 25, weight: .light))
        preview.contentTintColor = MapColors.secondary
        job = thumbnails.load(file, appearance: appearance) { [weak self] image in
            guard let self, self.file == file else { return }
            self.preview.contentTintColor = nil
            self.preview.imageScaling = .scaleProportionallyUpOrDown
            self.preview.image = image
        }
    }

    func markCurrent(_ active: Bool) {
        current = active
        check.isHidden = !active
        setAccessibilityValue(active ? "当前导图" : nil)
        updateBorder()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        paper.frame = CGRect(x: 1, y: 1, width: bounds.width - 2, height: max(0, bounds.height - 41))
        preview.frame = paper.bounds.insetBy(dx: 8, dy: 6)
        titleLabel.frame = CGRect(x: 3, y: paper.frame.maxY + 4, width: max(0, bounds.width - (current ? 24 : 6)), height: 18)
        folderLabel.frame = CGRect(x: 3, y: titleLabel.frame.maxY, width: bounds.width - 6, height: 16)
        check.frame = CGRect(x: bounds.width - 17, y: titleLabel.frame.minY + 2, width: 13, height: 13)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; updateBorder() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateBorder() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateBorder() }
    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            paper.layer?.borderColor = (current || chosen || hovered ? MapColors.accent : MapColors.line).cgColor
            paper.layer?.borderWidth = current || chosen ? 1.5 : 1
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "在访达中显示", action: #selector(revealFile), keyEquivalent: "")
        item.target = self
        return menu
    }
    @objc private func revealFile() {
        if let file { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
    }
}

private final class RecentItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("recentFile")
    var card: RecentCard { view as! RecentCard }
    override func loadView() { view = RecentCard(frame: .zero) }
    override var isSelected: Bool { didSet { card.chosen = isSelected } }
    override func prepareForReuse() {
        super.prepareForReuse()
        card.job?.cancel()
        card.file = nil
        card.chosen = false
        card.markCurrent(false)
    }
}

private final class RecentGrid: NSCollectionView {
    var openSelection: ((IndexPath) -> Void)?
    override func keyDown(with event: NSEvent) {
        if [36, 76, 49].contains(event.keyCode), let index = selectionIndexPaths.first {
            openSelection?(index)
        } else { super.keyDown(with: event) }
    }
}

final class RecentSidebar: EditorPlane, NSCollectionViewDataSource, NSSearchFieldDelegate {
    private let search = NSSearchField()
    private let grid = RecentGrid()
    private let scroll = NSScrollView()
    private let flow = NSCollectionViewFlowLayout()
    private let empty = editorLabel(size: 12, color: MapColors.secondary)
    private let message = editorLabel(size: 11, color: MapColors.secondary)
    private let thumbnails = RecentThumbnails()
    private let lookup = OperationQueue()
    private var generation = 0
    private var presented = false
    private var files: [RecentFile] = []
    private var filtered: [RecentFile] = []
    private var currentURL: URL?
    var onOpen: ((URL) -> Void)?

    init() {
        super.init(color: MapColors.sidebar)
        [search, scroll, empty, message].forEach { addSubview($0) }
        search.placeholderString = "搜索文件名或位置"
        search.setAccessibilityLabel("搜索最近打开的导图")
        search.delegate = self
        search.sendsWholeSearchString = true
        search.target = self
        search.action = #selector(submitSearch(_:))
        empty.alignment = .center
        empty.isHidden = true
        message.maximumNumberOfLines = 0
        message.lineBreakMode = .byWordWrapping
        message.isHidden = true
        lookup.maxConcurrentOperationCount = 1
        lookup.qualityOfService = .userInitiated
        flow.minimumLineSpacing = 12
        grid.collectionViewLayout = flow
        grid.register(RecentItem.self, forItemWithIdentifier: RecentItem.identifier)
        grid.isSelectable = true
        grid.backgroundColors = [.clear]
        grid.autoresizingMask = [.width]
        grid.dataSource = self
        grid.setAccessibilityLabel("最近打开的导图")
        grid.openSelection = { [weak self] index in
            guard let self, self.filtered.indices.contains(index.item) else { return }
            self.onOpen?(self.filtered[index.item].url)
        }
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = grid
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: RecentDocuments.changed, object: nil)
    }
    required init?(coder: NSCoder) { nil }

    func setCurrent(_ url: URL?) {
        currentURL = url?.standardizedFileURL.resolvingSymlinksInPath()
        for case let item as RecentItem in grid.visibleItems() {
            item.card.markCurrent(item.card.file?.url == currentURL)
        }
    }

    func setPresented(_ show: Bool) {
        guard presented != show else { return }
        presented = show
        if show {
            grid.reloadData()
            refresh()
        } else {
            generation += 1
            lookup.cancelAllOperations()
            thumbnails.cancel()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
        }
        super.viewWillMove(toWindow: newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSWindow.didBecomeKeyNotification, object: newWindow)
        } else { setPresented(false) }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if presented { grid.reloadData() }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        search.frame = CGRect(x: 12, y: 0, width: max(1, w - 24), height: 26)
        let textWidth = max(1, w - 28)
        let textHeight = message.isHidden ? 0 : ceil(message.cell?.cellSize(forBounds:
            CGRect(x: 0, y: 0, width: textWidth, height: 1000)).height ?? 18) + 8
        message.frame = CGRect(x: 14, y: h - textHeight - 6, width: textWidth, height: textHeight)
        scroll.frame = CGRect(x: 12, y: 37, width: max(1, w - 24), height: max(0, h - 44 - textHeight))
        let width = max(1, floor(scroll.contentSize.width))
        let size = CGSize(width: width, height: round(width * 0.43) + 41)
        if flow.itemSize != size { flow.itemSize = size }
        empty.frame = CGRect(x: 8, y: 64, width: max(0, w - 16), height: 24)
    }

    @objc private func refresh() {
        guard presented, window != nil else { return }
        generation += 1
        let ticket = generation
        let systemRecent = NSDocumentController.shared.recentDocumentURLs
        lookup.cancelAllOperations()
        lookup.addOperation { [weak self] in
            let files = RecentDocuments.files(systemRecent: systemRecent, library: try? MindDocument.localLibrary())
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == ticket else { return }
                self.files = files
                self.filter()
            }
        }
    }

    func focusSearch() { search.selectText(nil) }
    func showMessage(_ text: String = "") {
        message.stringValue = text
        message.isHidden = text.isEmpty
        needsLayout = true
    }
    func controlTextDidChange(_ obj: Notification) { filter() }
    @objc private func submitSearch(_ sender: NSSearchField) {
        guard !sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let first = filtered.first else { return }
        onOpen?(first.url)
    }
    private func filter() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = files.filter { $0.matches(query) }
        if filtered != matches {
            filtered = matches
            grid.reloadData()
        }
        empty.isHidden = !matches.isEmpty
        empty.stringValue = query.isEmpty ? "打开或保存的导图会出现在这里" : "没有找到匹配的导图"
    }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { filtered.count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: RecentItem.identifier, for: indexPath) as! RecentItem
        let card = item.card
        let file = filtered[indexPath.item]
        card.target = self
        card.action = #selector(openCard(_:))
        card.configure(file, thumbnails: thumbnails, appearance: effectiveAppearance)
        card.markCurrent(file.url == currentURL)
        return item
    }
    @objc private func openCard(_ sender: RecentCard) {
        if let file = sender.file { onOpen?(file.url) }
    }
}
