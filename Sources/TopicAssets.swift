import Foundation
import ImageIO
import UniformTypeIdentifiers

func topicImageThumbnail(_ data: Data, maxPixels: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

struct EmbeddedAsset {
    let data: Data
    let mediaType: String
    private let backing: AttachmentCopy?

    init(data: Data, mediaType: String) {
        self.data = data
        self.mediaType = mediaType
        backing = nil
    }

    init(file: URL, mediaType: String, size: Int) throws {
        if size > 32 * 1024 * 1024 {
            let copy = try AttachmentCopy(of: file)
            data = try Data(contentsOf: copy.url, options: .mappedIfSafe)
            backing = copy
        } else {
            data = try Data(contentsOf: file)
            backing = nil
        }
        self.mediaType = mediaType
    }
}

private final class AttachmentCopy {
    let url: URL
    private let folder: URL

    init(of source: URL) throws {
        let manager = FileManager.default
        folder = manager.temporaryDirectory.appendingPathComponent("墨枝导入-" + mapID(), isDirectory: true)
        url = folder.appendingPathComponent(source.lastPathComponent)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do { try manager.copyItem(at: source, to: url) }
        catch { try? manager.removeItem(at: folder); throw error }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

enum AssetInsertionKind {
    case automatic, image, file
}

struct ImportedAsset {
    let path: String
    let name: String
    let asset: EmbeddedAsset
    let imageSize: CGSize?

    var imageRecord: MapObject? {
        guard let imageSize else { return nil }
        return ["src": "xap:" + path, "width": Double(imageSize.width), "height": Double(imageSize.height)]
    }

    static func read(_ url: URL, as kind: AssetInsertionKind) throws -> ImportedAsset {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
        let name = url.lastPathComponent
        let type = info.contentType ?? UTType(filenameExtension: url.pathExtension)
        let asImage = kind == .image || (kind == .automatic && type?.conforms(to: .image) == true)
        let limit = asImage ? XMindFile.imageLimit : XMindFile.attachmentLimit
        guard info.isRegularFile == true else { throw ImportError.notFile(name) }
        guard let size = info.fileSize, size <= limit else { throw ImportError.tooLarge(name, limit) }
        let id = "mozhi-" + mapID()
        if asImage {
            let data = try Data(contentsOf: url)
            guard data.count <= limit else { throw ImportError.tooLarge(name, limit) }
            return try image(data, name: name, id: id)
        }
        let asset = try EmbeddedAsset(file: url, mediaType: type?.preferredMIMEType ?? "application/octet-stream", size: size)
        guard asset.data.count <= limit else { throw ImportError.tooLarge(name, limit) }
        return ImportedAsset(path: "attachments/\(id)/\(name)", name: name, asset: asset, imageSize: nil)
    }

    static func clipboardImage(_ data: Data) throws -> ImportedAsset {
        guard data.count <= XMindFile.imageLimit else { throw ImportError.tooLarge("剪贴板图片", XMindFile.imageLimit) }
        return try image(data, name: "剪贴板图片", id: "mozhi-" + mapID())
    }

    private static func image(_ data: Data, name: String, id: String) throws -> ImportedAsset {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width.isFinite, height.isFinite, width > 0, height > 0,
              let sourceType = CGImageSourceGetType(source), let type = UTType(sourceType as String) else {
            throw ImportError.invalidImage(name)
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
        let rotated = (5...8).contains(orientation)
        let natural = CGSize(width: rotated ? height : width, height: rotated ? width : height)
        let scale = min(1, 256 / natural.width, 176 / natural.height)
        let size = CGSize(width: max(1, floor(natural.width * scale)), height: max(1, floor(natural.height * scale)))
        let output: Data
        let extensionName: String
        let outputType: UTType
        if [.png, .jpeg, .gif].contains(type), let ext = type.preferredFilenameExtension {
            output = data
            extensionName = ext
            outputType = type
        } else {
            let previewOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
            ]
            let buffer = NSMutableData()
            guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, previewOptions as CFDictionary),
                  let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
                throw ImportError.invalidImage(name)
            }
            CGImageDestinationAddImage(destination, picture, nil)
            guard CGImageDestinationFinalize(destination) else { throw ImportError.invalidImage(name) }
            output = buffer as Data
            extensionName = "png"
            outputType = .png
        }
        return ImportedAsset(path: "resources/\(id).\(extensionName)", name: name,
                             asset: EmbeddedAsset(data: output, mediaType: outputType.preferredMIMEType ?? "image/png"),
                             imageSize: size)
    }

    private enum ImportError: LocalizedError {
        case notFile(String), tooLarge(String, Int), invalidImage(String)

        var errorDescription: String? {
            switch self {
            case .notFile(let name): return "「\(name)」不是可插入的单个文件。"
            case .tooLarge(let name, let limit): return "「\(name)」超过单个资源的 \(limit / 1_048_576) MB 读取上限。"
            case .invalidImage(let name): return "无法读取「\(name)」的图片内容。"
            }
        }
    }
}

func embeddedPath(_ link: String) -> String? {
    guard link.hasPrefix("xap:") else { return nil }
    let path = String(link.dropFirst(4))
    guard path.hasPrefix("resources/") || path.hasPrefix("attachments/") else { return nil }
    return path
}
