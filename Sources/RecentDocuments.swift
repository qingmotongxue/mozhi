import AppKit

final class RecentDocumentController: NSDocumentController {
    override func openDocument(withContentsOf url: URL, display displayDocument: Bool,
                               completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        super.openDocument(withContentsOf: url, display: displayDocument) { document, wasOpen, error in
            if error == nil, let file = document?.fileURL { RecentDocuments.record(file) }
            completionHandler(document, wasOpen, error)
        }
    }
}

struct RecentFile: Equatable {
    let url: URL
    let modified: Date
    let size: Int

    var name: String { url.deletingPathExtension().lastPathComponent }
    var folder: String { (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }
    func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedStandardContains(query) || folder.localizedStandardContains(query)
    }

    init?(_ source: URL) {
        guard source.isFileURL, source.pathExtension.lowercased() == "xmind" else { return nil }
        let url = source.standardizedFileURL.resolvingSymlinksInPath()
        guard !url.pathComponents.contains(".Trash"), !url.pathComponents.contains(".Trashes"),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
              info.isRegularFile == true else { return nil }
        self.url = url
        modified = info.contentModificationDate ?? .distantPast
        size = info.fileSize ?? 0
    }
}

enum RecentDocuments {
    static let changed = Notification.Name("MozhiRecentDocumentsChanged")
    private static let key = "recentMindMaps"
    private static let limit = 100
    private struct Record: Codable {
        let path: String
        let bookmark: Data?

        func file() -> RecentFile? {
            // Atomic saves can replace the inode. A bookmark is useful when the path itself disappears.
            if let file = RecentFile(URL(fileURLWithPath: path)) { return file }
            var stale = false
            guard let bookmark, let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                                   relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
            return RecentFile(url)
        }
    }

    private static func records() -> [Record] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? PropertyListDecoder().decode([Record].self, from: data)) ?? []
    }

    static func record(_ url: URL, replacing previous: URL? = nil) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { record(url, replacing: previous) }
            return
        }
        guard let file = RecentFile(url) else { return }
        // The old leaf no longer exists, so resolve its still-existing parent instead.
        let oldPath = previous.map { $0.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent($0.lastPathComponent).path }
        let entry = Record(path: file.url.path, bookmark: try? file.url.bookmarkData())
        var items = records().filter { $0.path != entry.path && $0.path != oldPath }
        items.insert(entry, at: 0)
        if let data = try? PropertyListEncoder().encode(Array(items.prefix(limit))) {
            UserDefaults.standard.set(data, forKey: key)
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func files(systemRecent: [URL], library: URL?) -> [RecentFile] {
        var seen = Set<URL>()
        var result: [RecentFile] = []
        func append(_ file: RecentFile?) {
            if let file, seen.insert(file.url).inserted { result.append(file) }
        }
        for record in records() { append(record.file()) }
        for url in systemRecent { append(RecentFile(url)) }
        if let library, let urls = try? FileManager.default.contentsOfDirectory(at: library,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey], options: .skipsHiddenFiles) {
            let local = urls.compactMap(RecentFile.init).sorted {
                $0.modified == $1.modified ? $0.url.path < $1.url.path : $0.modified > $1.modified
            }
            for file in local { append(file) }
        }
        return result
    }
}
