import AppKit

final class RecentThumbnails {
    private let cache = NSCache<NSString, NSImage>()
    private let queue = OperationQueue()

    init() {
        cache.totalCostLimit = 12 * 1024 * 1024
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
    }

    func cancel() { queue.cancelAllOperations() }

    func load(_ file: RecentFile, appearance: NSAppearance, completion: @escaping (NSImage) -> Void) -> Operation? {
        let key = "\(file.url.path)|\(file.modified.timeIntervalSinceReferenceDate)|\(file.size)|\(appearance.name.rawValue)" as NSString
        if let image = cache.object(forKey: key) {
            completion(image)
            return nil
        }
        let job = BlockOperation()
        job.addExecutionBlock { [weak job, cache] in
            guard let job, !job.isCancelled else { return }
            let scene: MapScene? = autoreleasepool {
                let status = try? file.url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                guard status?.ubiquitousItemDownloadingStatus != .notDownloaded,
                      let data = try? Data(contentsOf: file.url, options: .mappedIfSafe) else { return nil }
                var workbook = Workbook()
                guard let archive = try? XMindFile(data: data, workbook: &workbook),
                      let sheet = workbook.sheets.first, !job.isCancelled else { return nil }
                return MapScene(sheet: sheet, expanded: []) { path in
                    guard let data = archive.imageData(at: path), let cg = topicImageThumbnail(data, maxPixels: 256) else { return nil }
                    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            }
            guard let scene, !job.isCancelled else { return }
            // Only the offscreen AppKit drawing needs the main thread. Finish this image before decoding the next file.
            DispatchQueue.main.sync {
                guard !job.isCancelled,
                      let bitmap = try? MapCanvas.preview(scene, selection: [], appearance: appearance, maxDimension: 520),
                      let image = NSImage(data: bitmap.data) else { return }
                cache.setObject(image, forKey: key, cost: bitmap.width * bitmap.height * 4)
                completion(image)
            }
        }
        queue.addOperation(job)
        return job
    }
}
