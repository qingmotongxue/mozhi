import AppKit
import UniformTypeIdentifiers

enum WorkbookFormat: String, CaseIterable {
    case xmind
    case markdown = "md"

    var title: String {
        switch self {
        case .xmind: return "XMind 导图 (.xmind)"
        case .markdown: return "Markdown 大纲 (.md)"
        }
    }

    var contentType: UTType {
        switch self {
        case .xmind: return UTType(importedAs: MindDocument.xmindType)
        case .markdown: return UTType(filenameExtension: "md") ?? UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
        }
    }
}

final class WorkbookSavePanel: NSObject {
    let panel = NSSavePanel()
    let picker = NSPopUpButton()
    private(set) var format: WorkbookFormat

    init(stem: String, directory: URL?, format: WorkbookFormat) {
        self.format = format
        super.init()
        picker.addItems(withTitles: WorkbookFormat.allCases.map(\.title))
        picker.selectItem(withTitle: format.title)
        picker.setAccessibilityLabel("文件格式")
        picker.target = self
        picker.action = #selector(changeFormat)
        let row = NSStackView(views: [NSTextField(labelWithString: "文件格式"), picker])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        row.setFrameSize(row.fittingSize)
        panel.accessoryView = row
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let directory { panel.directoryURL = directory }
        configure(stem: stem.replacingOccurrences(of: "/", with: "／"))
    }

    @objc private func changeFormat() {
        let name = panel.nameFieldStringValue as NSString
        let oldFormat = format
        format = WorkbookFormat.allCases[picker.indexOfSelectedItem]
        let ext = name.pathExtension.lowercased()
        configure(stem: ext == oldFormat.rawValue || ext == format.rawValue ? name.deletingPathExtension : name as String)
    }

    private func configure(stem: String) {
        panel.allowedContentTypes = [format.contentType]
        panel.prompt = format == .markdown ? "导出" : "保存"
        panel.nameFieldStringValue = (stem.isEmpty ? "未命名" : stem) + "." + format.rawValue
    }
}
