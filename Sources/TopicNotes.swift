import AppKit

/// XMind's rich note is a sequence of text inserts. List attributes belong to the terminating newline.
enum TopicNotes {
    static let font = NSFont.systemFont(ofSize: 13)
    static let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: MapColors.ink]
    static let listAttribute = NSAttributedString.Key("MozhiNoteList")
    private static let orderedPrefix = try! NSRegularExpression(pattern: #"^[0-9]+\. "#)

    static func marker(_ text: String, kind: String) -> NSAttributedString {
        var attributes = base
        attributes[listAttribute] = kind
        return NSAttributedString(string: text, attributes: attributes)
    }

    static func listPrefix(_ line: String, in value: NSAttributedString, at location: Int) -> (kind: String, length: Int)? {
        guard location < value.length, let kind = value.attribute(listAttribute, at: location, effectiveRange: nil) as? String else { return nil }
        if kind == "bullet", line.hasPrefix("• ") { return ("bullet", 2) }
        let range = NSRange(location: 0, length: (line as NSString).length)
        guard kind == "ordered", let match = orderedPrefix.firstMatch(in: line, range: range) else { return nil }
        return ("ordered", match.range.length)
    }

    static func text(in topic: MapObject) -> NSAttributedString {
        let notes = topic["notes"] as? MapObject ?? [:]
        if let ops = (notes["ops"] as? MapObject)?["ops"] as? [MapObject], !ops.isEmpty {
            let result = NSMutableAttributedString()
            let paragraph = NSMutableAttributedString()
            var number = 0
            var endedParagraph = false
            for op in ops {
                guard let insert = op["insert"] as? String, !insert.isEmpty else { continue }
                let attributes = op["attributes"] as? MapObject ?? [:]
                let style = textStyle(attributes)
                let lines = insert.components(separatedBy: "\n")
                for (index, line) in lines.enumerated() {
                    if index > 0 {
                        let list = attributes["list"] as? String
                        number = list == "ordered" ? number + 1 : 0
                        let prefix = list == "bullet" ? "• " : (number > 0 ? "\(number). " : "")
                        if let list, !prefix.isEmpty { result.append(marker(prefix, kind: list)) }
                        result.append(paragraph)
                        result.append(NSAttributedString(string: "\n", attributes: base))
                        paragraph.mutableString.setString("")
                        endedParagraph = true
                    }
                    if !line.isEmpty {
                        paragraph.append(NSAttributedString(string: line, attributes: style))
                        endedParagraph = false
                    }
                }
            }
            result.append(paragraph)
            if endedParagraph { result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1)) }
            if result.length > 0 { return result }
        }
        let html = (notes["html"] as? MapObject)?["content"]
        if let paragraphs = (html as? MapObject)?["paragraphs"] as? [MapObject] {
            let result = NSMutableAttributedString()
            func append(_ spans: [MapObject], link: String? = nil) {
                for span in spans {
                    if let children = span["spans"] as? [MapObject] { append(children, link: span["href"] as? String ?? link) }
                    else if let text = span["text"] as? String {
                        let css = (span["style"] as? MapObject)?["properties"] as? [String: String] ?? [:]
                        var attrs = cssAttributes(css)
                        attrs["link"] = link
                        result.append(NSAttributedString(string: text, attributes: textStyle(attrs)))
                    }
                }
            }
            for (index, p) in paragraphs.enumerated() {
                if index > 0 { result.append(NSAttributedString(string: "\n", attributes: base)) }
                append(p["spans"] as? [MapObject] ?? [])
            }
            if result.length > 0 { return result }
        }
        if let xml = html as? String ?? (notes["realHTML"] as? MapObject)?["content"] as? String,
           !xml.localizedCaseInsensitiveContains("<!DOCTYPE"),
           let root = try? XMLElement(xmlString: "<body xmlns:xhtml=\"http://www.w3.org/1999/xhtml\" xmlns:xlink=\"http://www.w3.org/1999/xlink\">" + xml + "</body>"),
           let rich = readXML(root), rich.length > 0 { return rich }
        let plain = (notes["plain"] as? MapObject)?["content"] as? String ?? ""
        return NSAttributedString(string: plain, attributes: base)
    }

    private static func cssAttributes(_ css: [String: String]) -> MapObject {
        ["bold": css["fo:font-weight"] == "bold" || css["font-weight"] == "bold",
         "italic": css["fo:font-style"] == "italic" || css["font-style"] == "italic",
         "underline": css["fo:text-decoration"] == "underline" || css["text-decoration"] == "underline"]
    }

    static func textStyle(_ values: MapObject) -> [NSAttributedString.Key: Any] {
        var attrs = base
        var f = font
        if values["bold"] as? Bool == true { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
        if values["italic"] as? Bool == true {
            f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask)
            if !NSFontManager.shared.traits(of: f).contains(.italicFontMask) { attrs[.obliqueness] = 0.18 }
        }
        attrs[.font] = f
        if values["underline"] as? Bool == true { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if let link = values["link"] as? String, let url = TopicLink.webURL(link) { attrs[.link] = url }
        return attrs
    }

    static func styles(_ attrs: [NSAttributedString.Key: Any]) -> MapObject {
        var result: MapObject = [:]
        let traits = NSFontManager.shared.traits(of: attrs[.font] as? NSFont ?? font)
        if traits.contains(.boldFontMask) { result["bold"] = true }
        if traits.contains(.italicFontMask) || (attrs[.obliqueness] as? NSNumber)?.doubleValue ?? 0 != 0 { result["italic"] = true }
        if (attrs[.underlineStyle] as? NSNumber)?.intValue ?? 0 != 0 { result["underline"] = true }
        if let link = (attrs[.link] as? URL)?.absoluteString ?? (attrs[.link] as? String) { result["link"] = link }
        return result
    }

    static func record(_ value: NSAttributedString, previous: MapObject?) -> MapObject? {
        var notes = previous ?? [:]
        for key in ["plain", "html", "realHTML", "ops"] { notes.removeValue(forKey: key) }
        guard value.length > 0 else { return notes.isEmpty ? nil : notes }
        var ops: [MapObject] = [], paragraphs: [MapObject] = []
        var offset = 0
        for line in value.string.components(separatedBy: "\n") {
            let prefix = listPrefix(line, in: value, at: offset)
            let length = (line as NSString).length
            let skip = prefix?.length ?? 0
            var spans: [MapObject] = []
            value.enumerateAttributes(in: NSRange(location: offset + skip, length: length - skip)) { attributes, range, _ in
                let text = (value.string as NSString).substring(with: range)
                let attrs = styles(attributes)
                var op: MapObject = ["insert": text], span: MapObject = ["text": text]
                if !attrs.isEmpty { op["attributes"] = attrs }
                var css: [String: String] = [:]
                if attrs["bold"] != nil { css["fo:font-weight"] = "bold" }
                if attrs["italic"] != nil { css["fo:font-style"] = "italic" }
                if attrs["underline"] != nil { css["fo:text-decoration"] = "underline" }
                if !css.isEmpty { span["style"] = ["properties": css] }
                if let link = attrs["link"] { span = ["href": link, "spans": [span]] }
                spans.append(span)
                ops.append(op)
            }
            if let prefix {
                spans.insert(["text": (line as NSString).substring(to: skip)], at: 0)
                ops.append(["insert": "\n", "attributes": ["list": prefix.kind]])
            } else { ops.append(["insert": "\n"]) }
            paragraphs.append(["spans": spans])
            offset += length + 1
        }
        notes["plain"] = ["content": value.string]
        notes["ops"] = ["ops": ops]
        notes["html"] = ["content": ["paragraphs": paragraphs]]
        return notes
    }

    /// Build legacy XHTML using XML text nodes so user-supplied text is always escaped.
    static func legacyHTML(_ topic: MapObject) -> XMLElement {
        let html = XMLElement(name: "html")
        html.addNamespace(XMLNode.namespace(withName: "xhtml", stringValue: "http://www.w3.org/1999/xhtml") as! XMLNode)
        let value = text(in: topic)
        var offset = 0
        var listContainer: XMLElement?, lastKind: String?
        for line in value.string.components(separatedBy: "\n") {
            let prefix = listPrefix(line, in: value, at: offset)
            if let prefix, lastKind != prefix.kind {
                listContainer = XMLElement(name: prefix.kind == "bullet" ? "xhtml:ul" : "xhtml:ol")
                if let listContainer { html.addChild(listContainer) }
            } else if prefix == nil { listContainer = nil }
            lastKind = prefix?.kind
            let paragraph = XMLElement(name: prefix == nil ? "xhtml:p" : "xhtml:li")
            (listContainer ?? html).addChild(paragraph)
            let length = (line as NSString).length, skip = prefix?.length ?? 0
            value.enumerateAttributes(in: NSRange(location: offset + skip, length: length - skip)) { attributes, range, _ in
                let style = styles(attributes)
                var parent = paragraph
                for (key, tag) in [("link", "a"), ("bold", "b"), ("italic", "i"), ("underline", "u")] where style[key] != nil {
                    let child = XMLElement(name: "xhtml:" + tag)
                    if key == "link", let href = style[key] as? String {
                        child.addAttribute(XMLNode.attribute(withName: "href", stringValue: href) as! XMLNode)
                    }
                    parent.addChild(child)
                    parent = child
                }
                parent.addChild(XMLNode.text(withStringValue: (value.string as NSString).substring(with: range)) as! XMLNode)
            }
            offset += length + 1
        }
        return html
    }

    static func readXML(_ root: XMLElement) -> NSAttributedString? {
        let result = NSMutableAttributedString()
        var hasParagraph = false
        func visit(_ node: XMLNode, _ inherited: MapObject, prefix: String = "") {
            guard let element = node as? XMLElement else {
                if node.kind == .text, let text = node.stringValue, !text.isEmpty {
                    result.append(NSAttributedString(string: text, attributes: textStyle(inherited)))
                }
                return
            }
            let tag = (element.localName ?? "").lowercased()
            var attrs = inherited
            if ["p", "li", "div"].contains(tag) {
                if hasParagraph { result.append(NSAttributedString(string: "\n", attributes: base)) }
                hasParagraph = true
                if !prefix.isEmpty { result.append(marker(prefix, kind: prefix == "• " ? "bullet" : "ordered")) }
            }
            switch tag {
            case "b", "strong": attrs["bold"] = true
            case "i", "em": attrs["italic"] = true
            case "u": attrs["underline"] = true
            case "a": attrs["link"] = (element.attribute(forName: "href") ?? element.attribute(forName: "xlink:href"))?.stringValue
            case "br": result.append(NSAttributedString(string: "\n", attributes: base)); return
            case "script", "style", "head": return
            default: break
            }
            if let style = element.attribute(forName: "style")?.stringValue {
                var css: [String: String] = [:]
                for item in style.split(separator: ";") {
                    let pair = item.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    if pair.count == 2 { css[pair[0]] = pair[1] }
                }
                for (key, value) in cssAttributes(css) where (value as? Bool) == true { attrs[key] = value }
            }
            var number = 0
            for child in element.children ?? [] {
                if child.kind == .text, ["html","body","ol","ul"].contains(tag),
                   child.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { continue }
                if (child as? XMLElement)?.localName == "li" { number += 1 }
                visit(child, attrs, prefix: tag == "ul" ? "• " : (tag == "ol" ? "\(number). " : ""))
            }
        }
        visit(root, [:])
        return result
    }
}
