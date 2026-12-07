import AppKit

enum TopicInsert: Int {
    case note, labels, web, topic, file, folder

    var title: String {
        switch self {
        case .note: return "笔记"
        case .labels: return "标签"
        case .web: return "网页"
        case .topic: return "主题"
        case .file: return "本地文件"
        case .folder: return "本地文件夹"
        }
    }

    static func addItems(to menu: NSMenu, target: AnyObject, action: Selector, topicID: String? = nil) {
        func add(_ kind: Self, _ icon: String, to parent: NSMenu) {
            let item = parent.addItem(withTitle: kind.title, action: action, keyEquivalent: "")
            item.target = target
            item.tag = kind.rawValue
            item.representedObject = topicID
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        }
        add(.note, "note.text", to: menu)
        add(.labels, "tag", to: menu)
        let item = menu.addItem(withTitle: "链接", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
        let links = NSMenu(title: "链接")
        add(.web, "globe", to: links)
        add(.topic, "arrow.turn.down.right", to: links)
        add(.file, "doc", to: links)
        add(.folder, "folder", to: links)
        item.submenu = links
    }
}

struct TopicDestination {
    let id: String
    let title: String
    let location: String
}

extension Workbook {
    func visitTopics(_ visit: (MapObject, String, String) -> Void) {
        func walk(_ topic: MapObject, sheet: String, parent: String) {
            visit(topic, sheet, parent)
            for group in ["attached", "detached", "summary"] {
                for child in topic.children(group) { walk(child, sheet: sheet, parent: topic.displayTitle) }
            }
        }
        for sheet in sheets { walk(sheet.root, sheet: sheet.title, parent: "") }
    }
}

final class TopicInspector: EditorPlane, NSTextViewDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let kind: TopicInsert
    let topicID: String
    let sheetID: String
    let note = NoteEditor()
    let input = NSTextField()
    let apply = EditorButton("完成", help: "保存到主题", primary: true)
    let cancel = EditorButton("", icon: "xmark", help: "取消编辑")
    let autoSort = NSButton(checkboxWithTitle: "自动排序", target: nil, action: nil)
    var onFinish: ((Bool) -> Void)?
    private let heading: NSTextField
    private let message = editorLabel("", size: 11, color: .systemRed)
    private let scroll = NSScrollView()
    private var buttons: [EditorButton] = []
    private let noteLink = NSTextField()
    private let confirmLink = EditorButton("", icon: "checkmark", help: "应用笔记超链接")
    private var linkRange: NSRange?
    private let table = NSTableView()
    private var destinations: [TopicDestination] = [], visible: [TopicDestination] = []
    private var knownLabels: [String] = []
    private var labelButtons: [EditorButton] = []
    private let originalNote: NSAttributedString
    private let originalLabels: [String]
    private var sortChanged = false
    private var labelsChanged = false
    private var originalInput = ""
    private let initialHref: String
    static let sortPreference = "MozhiSortTopicLabels"

    var preferredSize: CGSize {
        switch kind {
        case .note: return CGSize(width: 350, height: 230)
        case .labels: return CGSize(width: 330, height: knownLabels.isEmpty ? 112 : 166)
        case .topic: return CGSize(width: 360, height: 260)
        default: return CGSize(width: 340, height: 109)
        }
    }

    init(kind: TopicInsert, topic: MapObject, sheetID: String, workbook: Workbook) {
        self.kind = kind
        topicID = topic.id
        self.sheetID = sheetID
        initialHref = topic.link
        originalNote = kind == .note ? TopicNotes.text(in: topic) : NSAttributedString(string: "")
        originalLabels = topic.labels
        heading = editorLabel(kind == .web ? "网页链接" : kind == .topic ? "链接到主题" : kind.title, size: 14, weight: .semibold)
        super.init(color: MapColors.chrome)
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        shadow = NSShadow()
        shadow?.shadowBlurRadius = 10
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
        shadow?.shadowColor = .black.withAlphaComponent(0.2)
        [heading, cancel, apply, message].forEach(addSubview)
        cancel.target = self
        cancel.action = #selector(cancelEdit)
        apply.target = self
        apply.action = #selector(finishEdit)
        input.bezelStyle = .roundedBezel
        input.delegate = self
        input.setAccessibilityLabel(heading.stringValue)
        if kind == .note {
            setupNote()
        } else {
            addSubview(input)
            switch kind {
            case .labels:
                input.placeholderString = "添加标签，用逗号分隔"
                input.stringValue = topic.labels.joined(separator: "，")
                var labels = Set<String>()
                workbook.visitTopics { item, _, _ in labels.formUnion(item.labels) }
                knownLabels = labels.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                autoSort.state = UserDefaults.standard.object(forKey: Self.sortPreference) as? Bool == false ? .off : .on
                autoSort.target = self
                autoSort.action = #selector(toggleSort)
                addSubview(autoSort)
                refreshSuggestions()
            case .web:
                input.placeholderString = "输入或粘贴网址"
                if let url = URL(string: topic.link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    input.stringValue = topic.link
                }
            case .topic:
                input.placeholderString = "搜索画布或主题"
                workbook.visitTopics { item, sheet, parent in
                    guard item.id != topic.id else { return }
                    destinations.append(TopicDestination(id: item.id, title: item.displayTitle,
                        location: parent.isEmpty ? sheet : "\(sheet) › \(parent)"))
                }
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("destination"))
                table.addTableColumn(column)
                table.headerView = nil
                table.rowHeight = 30
                table.style = .plain
                table.delegate = self
                table.dataSource = self
                table.target = self
                table.doubleAction = #selector(finishEdit)
                table.setAccessibilityLabel("可链接的主题")
                scroll.hasVerticalScroller = true
                scroll.autohidesScrollers = true
                scroll.documentView = table
                addSubview(scroll)
                filterTargets()
            default: break
            }
        }
        originalInput = input.stringValue
        viewDidChangeEffectiveAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = MapColors.line.cgColor }
    }

    func focus() {
        guard kind != .note else {
            window?.makeFirstResponder(note)
            note.setSelectedRange(NSRange(location: note.string.utf16.count, length: 0))
            return
        }
        window?.makeFirstResponder(input)
        if kind == .labels { (input.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: input.stringValue.utf16.count, length: 0)) }
    }

    private func setupNote() {
        note.isRichText = true
        note.importsGraphics = false
        note.allowsUndo = true
        note.isVerticallyResizable = true
        note.isHorizontallyResizable = false
        note.minSize = .zero
        note.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        note.autoresizingMask = [.width]
        note.textContainer?.widthTracksTextView = true
        note.textContainerInset = CGSize(width: 5, height: 6)
        note.backgroundColor = MapColors.control
        note.isAutomaticQuoteSubstitutionEnabled = false
        note.textStorage?.setAttributedString(originalNote)
        note.typingAttributes = TopicNotes.base
        note.delegate = self
        note.setAccessibilityLabel("笔记正文")
        note.onCancel = { [weak self] in self?.cancelEdit() }
        scroll.documentView = note
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        addSubview(scroll)
        let formats = [("bold", "加粗"), ("italic", "斜体"), ("underline", "下划线"), ("list.bullet", "项目符号列表"),
                       ("list.number", "编号列表"), ("link", "笔记超链接")]
        for (index, format) in formats.enumerated() {
            let button = EditorButton("", icon: format.0, help: format.1)
            button.tag = index
            button.target = self
            button.action = #selector(formatNote(_:))
            buttons.append(button)
            addSubview(button)
        }
        noteLink.bezelStyle = .roundedBezel
        noteLink.placeholderString = "输入链接网址"
        noteLink.setAccessibilityLabel("笔记超链接网址")
        noteLink.delegate = self
        confirmLink.target = self
        confirmLink.action = #selector(saveNoteLink)
        [noteLink, confirmLink].forEach { addSubview($0); $0.isHidden = true }
    }

    var noteChanged: Bool { !originalNote.isEqual(to: note.attributedString()) }

    private var inputValue: String { input.currentEditor()?.string ?? input.stringValue }
    private func labelValues() -> [String] {
        var seen = Set<String>()
        return inputValue.components(separatedBy: CharacterSet(charactersIn: "、,，\n")).compactMap {
            let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty && seen.insert(name).inserted ? name : nil
        }
    }
    var labels: [String] {
        guard labelsChanged || sortChanged || inputValue != originalInput else { return originalLabels }
        let labels = labelValues()
        return autoSort.state == .on ? labels.sorted { $0.localizedStandardCompare($1) == .orderedAscending } : labels
    }
    var href: String? {
        if kind == .topic { return visible.indices.contains(table.selectedRow) ? "xmind:#" + visible[table.selectedRow].id : nil }
        let value = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return originalInput.isEmpty ? initialHref : "" }
        return TopicLink.webURL(value)?.absoluteString
    }
    private func fail(_ text: String) { message.stringValue = text; needsLayout = true }

    func validate() -> Bool {
        if kind == .note && linkRange != nil && !commitNoteLink() { return false }
        if kind == .web && href == nil { fail("请输入有效的网页地址"); return false }
        if kind == .topic && href == nil { fail("请选择目标主题"); return false }
        return true
    }

    @objc private func finishEdit() { onFinish?(true) }
    @objc private func cancelEdit() { onFinish?(false) }
    @objc private func toggleSort() {
        sortChanged = true
        UserDefaults.standard.set(autoSort.state == .on, forKey: Self.sortPreference)
    }

    @objc private func formatNote(_ sender: NSButton) {
        if note.hasMarkedText() { note.unmarkText() }
        if sender.tag == 5 {
            let selected = note.linkSelection()
            linkRange = selected.range
            noteLink.stringValue = selected.url ?? ""
            noteLink.isHidden = false; confirmLink.isHidden = false
            needsLayout = true
            window?.makeFirstResponder(noteLink)
            return
        }
        window?.makeFirstResponder(note)
        if sender.tag < 3 { note.toggle(["bold","italic","underline"][sender.tag]) }
        else { note.toggleList(sender.tag == 3 ? "bullet" : "ordered") }
        reflectFormat()
    }

    private func reflectFormat() {
        guard buttons.count >= 3 else { return }
        let range = note.selectedRange()
        let attrs = range.length > 0 ? note.textStorage?.attributes(at: range.location, effectiveRange: nil) : nil
        let styles = TopicNotes.styles(attrs ?? note.typingAttributes)
        for (index, key) in ["bold", "italic", "underline"].enumerated() { buttons[index].activate(styles[key] != nil) }
    }
    func textViewDidChangeSelection(_ notification: Notification) { reflectFormat() }

    @objc private func saveNoteLink() { _ = commitNoteLink() }
    private func commitNoteLink() -> Bool {
        guard let range = linkRange else { return true }
        let raw = (noteLink.currentEditor()?.string ?? noteLink.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        let url = TopicLink.webURL(raw)
        guard raw.isEmpty || url != nil else { fail("请输入有效的网页地址"); return false }
        if !raw.isEmpty || range.length > 0 { note.applyLink(url, range: range) }
        closeNoteLink()
        return true
    }
    private func closeNoteLink() {
        linkRange = nil; noteLink.isHidden = true; confirmLink.isHidden = true
        message.stringValue = ""
        needsLayout = true
        window?.makeFirstResponder(note)
    }
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let raw = (link as? URL)?.absoluteString ?? link as? String, let url = TopicLink.webURL(raw) { _ = note.openLink(url) }
        return true
    }

    private func refreshSuggestions() {
        labelButtons.forEach { $0.removeFromSuperview() }; labelButtons.removeAll()
        let selected = Set(labelValues())
        let pieces = inputValue.components(separatedBy: CharacterSet(charactersIn: "、,，\n"))
        let term = pieces.last?.trimmingCharacters(in: .whitespaces) ?? ""
        let filtering = !term.isEmpty && !knownLabels.contains(term)
        let matches = filtering ? knownLabels.filter { $0.localizedCaseInsensitiveContains(term) } : knownLabels
        for label in matches.prefix(10) {
            let button = EditorButton(label, help: label)
            button.toolTip = label
            button.activate(selected.contains(label))
            button.target = self
            button.action = #selector(toggleLabel(_:))
            labelButtons.append(button)
            addSubview(button)
        }
        needsLayout = true
    }

    @objc private func toggleLabel(_ sender: NSButton) {
        guard let name = sender.toolTip else { return }
        var values = labelValues()
        if values.contains(name) { values.removeAll { $0 == name } }
        else {
            if let last = values.last, !knownLabels.contains(last), name.localizedCaseInsensitiveContains(last) { values.removeLast() }
            values.append(name)
        }
        let text = values.joined(separator: "，") + (values.isEmpty ? "" : "，")
        input.stringValue = text
        input.currentEditor()?.string = text
        labelsChanged = true
        refreshSuggestions()
        window?.makeFirstResponder(input)
        (input.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
    }

    func controlTextDidChange(_ notification: Notification) {
        message.stringValue = ""
        if notification.object as? NSControl === input {
            if kind == .topic { filterTargets() }
            if kind == .labels { labelsChanged = true; refreshSuggestions() }
        }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if command == #selector(NSResponder.cancelOperation(_:)) {
            if control === noteLink { closeNoteLink() } else { cancelEdit() }
        } else if command == #selector(NSResponder.insertNewline(_:)) {
            if control === noteLink { saveNoteLink() } else { finishEdit() }
        } else if kind == .topic, command == #selector(NSResponder.moveDown(_:)) || command == #selector(NSResponder.moveUp(_:)) {
            if !visible.isEmpty {
                let row = max(0, min(visible.count - 1, table.selectedRow + (command == #selector(NSResponder.moveDown(_:)) ? 1 : -1)))
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
        } else { return false }
        return true
    }

    private func filterTargets() {
        let term = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        visible = term.isEmpty ? destinations : destinations.filter {
            $0.title.localizedCaseInsensitiveContains(term) || $0.location.localizedCaseInsensitiveContains(term)
        }
        table.reloadData()
        let previous = visible.firstIndex { "xmind:#" + $0.id == initialHref }
        if let index = previous ?? (visible.count == 1 ? 0 : nil) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        } else { table.deselectAll(nil) }
        message.stringValue = visible.isEmpty ? "没有匹配的主题" : ""
    }
    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visible.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("topic-target")
        let label = table.makeView(withIdentifier: id, owner: self) as? NSTextField ?? editorLabel(size: 12)
        label.identifier = id
        let target = visible[row]
        label.stringValue = target.title + "  ·  " + target.location
        label.toolTip = label.stringValue
        return label
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        heading.frame = CGRect(x: 12, y: 10, width: w - 130, height: 21)
        cancel.frame = CGRect(x: w - 34, y: 6, width: 26, height: 26)
        apply.frame = CGRect(x: w - 91, y: 6, width: 54, height: 26)
        if kind == .note {
            for (i, b) in buttons.enumerated() { b.frame = CGRect(x: 10 + i * 31, y: 37, width: 28, height: 25) }
            let extra: CGFloat = linkRange == nil ? 0 : 32
            noteLink.frame = CGRect(x: 10, y: 68, width: w - 54, height: 24)
            confirmLink.frame = CGRect(x: w - 40, y: 66, width: 29, height: 26)
            scroll.frame = CGRect(x: 10, y: 68 + extra, width: w - 20, height: h - 80 - extra - (message.stringValue.isEmpty ? 0 : 18))
            note.setFrameSize(CGSize(width: scroll.contentSize.width, height: max(note.frame.height, scroll.contentSize.height)))
        } else {
            input.frame = CGRect(x: 10, y: 42, width: w - 20, height: 26)
            if kind == .labels {
                autoSort.frame = CGRect(x: w - 186, y: 8, width: 89, height: 22)
                var x: CGFloat = 11, y: CGFloat = 77
                for button in labelButtons {
                    let width = min(w - 22, max(38, ceil(button.attributedTitle.size().width) + 15))
                    if x + width > w - 10 { x = 11; y += 27 }
                    button.isHidden = y + 24 > h - 5
                    button.frame = CGRect(x: x, y: y, width: width, height: 24)
                    x += width + 4
                }
            } else if kind == .topic {
                scroll.frame = CGRect(x: 9, y: 78, width: w - 18, height: h - 89)
                table.tableColumns.first?.width = scroll.contentSize.width
            }
        }
        message.frame = CGRect(x: 13, y: h - 25, width: w - 26, height: 17)
        message.isHidden = message.stringValue.isEmpty
    }
}
