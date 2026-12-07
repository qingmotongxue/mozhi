import AppKit

final class NoteEditor: NSTextView {
    var onCancel: (() -> Void)?
    var openLink: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
    func toggle(_ key: String) {
        let range = selectedRange()
        let first = range.length == 0 ? typingAttributes : textStorage?.attributes(at: range.location, effectiveRange: nil) ?? [:]
        let enable = TopicNotes.styles(first)[key] == nil
        func adjusted(_ attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            var styles = TopicNotes.styles(attrs)
            styles[key] = enable ? true : nil
            var result = TopicNotes.textStyle(styles)
            result[TopicNotes.listAttribute] = attrs[TopicNotes.listAttribute]
            return result
        }
        guard range.length > 0, let storage = textStorage else {
            typingAttributes = adjusted(typingAttributes)
            return
        }
        let copy = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        storage.enumerateAttributes(in: range) { attrs, span, _ in
            copy.setAttributes(adjusted(attrs), range: NSRange(location: span.location - range.location, length: span.length))
        }
        insertText(copy, replacementRange: range)
        setSelectedRange(range)
    }

    func toggleList(_ kind: String) {
        guard let storage = textStorage else { return }
        let string = self.string as NSString
        let selection = selectedRange()
        let range = string.paragraphRange(for: selection)
        let original = storage.attributedSubstring(from: range)
        var lines = original.string.components(separatedBy: "\n")
        let trailingNewline = original.string.hasSuffix("\n")
        if trailingNewline { lines.removeLast() }
        var position = 0
        let prefixes = lines.map { line in
            defer { position += line.utf16.count + 1 }
            return TopicNotes.listPrefix(line, in: original, at: position)
        }
        let remove = prefixes.allSatisfy { $0?.kind == kind }
        let result = NSMutableAttributedString()
        var offset = 0
        var caret = selection.location
        for (index, line) in lines.enumerated() {
            let length = (line as NSString).length
            let skip = prefixes[index]?.length ?? 0
            let marker = remove ? "" : (kind == "bullet" ? "• " : "\(index + 1). ")
            let start = range.location + offset
            if selection.location >= start, selection.location <= start + length {
                caret = range.location + result.length + marker.utf16.count + max(0, selection.location - start - skip)
            }
            result.append(TopicNotes.marker(marker, kind: kind))
            result.append(original.attributedSubstring(from: NSRange(location: offset + skip, length: length - skip)))
            offset += length
            if index + 1 < lines.count || trailingNewline {
                result.append(original.attributedSubstring(from: NSRange(location: offset, length: 1)))
                offset += 1
            }
        }
        insertText(result, replacementRange: range)
        setSelectedRange(selection.length == 0 ? NSRange(location: caret, length: 0) :
            NSRange(location: range.location, length: result.length - (trailingNewline ? 1 : 0)))
    }

    override func insertNewline(_ sender: Any?) {
        let source = string as NSString, selection = selectedRange()
        let range = source.paragraphRange(for: NSRange(location: selection.location, length: 0))
        let line = source.substring(with: range)
        guard selection.length == 0, let storage = textStorage, let prefix = TopicNotes.listPrefix(line, in: storage, at: range.location),
              selection.location >= range.location + prefix.length else { super.insertNewline(sender); return }
        if line.trimmingCharacters(in: .newlines).utf16.count == prefix.length {
            insertText("", replacementRange: NSRange(location: range.location, length: prefix.length))
        } else {
            let number = Int(line.prefix(while: { $0.isNumber })) ?? 0
            let marker = prefix.kind == "bullet" ? "• " : "\((number < Int.max ? number : 0) + 1). "
            let next = NSMutableAttributedString(string: "\n", attributes: TopicNotes.base)
            next.append(TopicNotes.marker(marker, kind: prefix.kind))
            insertText(next, replacementRange: selection)
        }
    }

    func applyLink(_ url: URL?, range: NSRange) {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        if range.length == 0 {
            guard let url else { return }
            var attributes = typingAttributes
            attributes[.link] = url
            insertText(NSAttributedString(string: url.absoluteString, attributes: attributes), replacementRange: range)
            typingAttributes.removeValue(forKey: .link)
        } else {
            let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
            let local = NSRange(location: 0, length: text.length)
            if let url { text.addAttribute(.link, value: url, range: local) }
            else { text.removeAttribute(.link, range: local) }
            insertText(text, replacementRange: range)
            setSelectedRange(range)
        }
    }

    func linkSelection() -> (range: NSRange, url: String?) {
        let selection = selectedRange()
        guard let storage = textStorage, selection.location < storage.length else { return (selection, nil) }
        var effective = NSRange()
        let value = storage.attribute(.link, at: selection.location, effectiveRange: &effective)
        let url = (value as? URL)?.absoluteString ?? (value as? String)
        return (selection.length == 0 && url != nil ? effective : selection, url)
    }

    private var pressedLink: URL?
    private var linkPress = CGPoint.zero
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pressedLink = nil
        if event.clickCount == 1, event.modifierFlags.intersection([.shift,.option,.command,.control]).isEmpty,
           let layout = layoutManager, let container = textContainer {
            let local = CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
            let glyph = layout.glyphIndex(for: local, in: container)
            if glyph < layout.numberOfGlyphs,
               layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local),
               let url = textStorage?.attribute(.link, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? URL,
               TopicLink.webURL(url.absoluteString) != nil {
                pressedLink = url
                linkPress = point
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard pressedLink != nil else { super.mouseDragged(with: event); return }
        let point = convert(event.locationInWindow, from: nil)
        if hypot(point.x - linkPress.x, point.y - linkPress.y) > 4 {
            let first = characterIndexForInsertion(at: linkPress), last = characterIndexForInsertion(at: point)
            setSelectedRange(NSRange(location: min(first, last), length: abs(first - last)))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let url = pressedLink else { super.mouseUp(with: event); return }
        pressedLink = nil
        let point = convert(event.locationInWindow, from: nil)
        if hypot(point.x - linkPress.x, point.y - linkPress.y) <= 4 { _ = openLink(url) }
    }
}
