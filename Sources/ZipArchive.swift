import Foundation
import zlib

enum MapFileError: LocalizedError {
    case invalidArchive, encrypted, unsupportedArchive, invalidWorkbook, oversized

    var errorDescription: String? {
        switch self {
        case .invalidArchive: return "无法读取这个 .xmind 文件的压缩包。文件可能不完整。"
        case .encrypted: return "这个 .xmind 文件有密码保护。请先用 XMind 保存一份无密码副本。"
        case .unsupportedArchive: return "这个文件使用了墨枝暂不支持的压缩方式。"
        case .invalidWorkbook: return "没有找到可读取的思维导图内容。"
        case .oversized: return "文件的大小或嵌套层级超出了墨枝的读取范围。"
        }
    }
}

struct ZipArchive {
    private struct Entry {
        let name: String
        let header: Data
        let localOffset: Int
        let packedSize: Int
        let unpackedSize: Int
        let flags: UInt16
        let method: UInt16
        let checksum: UInt32
    }

    private let bytes: Data
    private let entries: [Entry]
    private let directoryOffset: Int
    private let comment: Data

    var names: [String] { entries.map(\.name) }

    init(_ bytes: Data) throws {
        guard bytes.count >= 22 else { throw MapFileError.invalidArchive }
        let searchStart = max(0, bytes.count - 65_557)
        guard let end = stride(from: bytes.count - 22, through: searchStart, by: -1).first(where: {
            bytes.u32($0) == 0x06054b50 && $0 + 22 + Int(bytes.u16($0 + 20)) == bytes.count
        }) else { throw MapFileError.invalidArchive }
        let count = Int(bytes.u16(end + 10))
        let directorySize = Int(bytes.u32(end + 12))
        let directoryOffset = Int(bytes.u32(end + 16))
        guard bytes.u16(end + 4) == 0, bytes.u16(end + 6) == 0,
              Int(bytes.u16(end + 8)) == count, count < 65_535,
              directoryOffset + directorySize <= end else {
            throw MapFileError.unsupportedArchive
        }

        var cursor = directoryOffset
        var entries: [Entry] = []
        var seen = Set<String>()
        for _ in 0..<count {
            guard cursor + 46 <= end, bytes.u32(cursor) == 0x02014b50 else {
                throw MapFileError.invalidArchive
            }
            let nameSize = Int(bytes.u16(cursor + 28))
            let extraSize = Int(bytes.u16(cursor + 30))
            let commentSize = Int(bytes.u16(cursor + 32))
            let next = cursor + 46 + nameSize + extraSize + commentSize
            let offset = Int(bytes.u32(cursor + 42))
            let packedSize = Int(bytes.u32(cursor + 20))
            let unpackedSize = Int(bytes.u32(cursor + 24))
            guard nameSize > 0, next <= end, offset + 30 <= directoryOffset,
                  bytes.u32(offset) == 0x04034b50, packedSize < Int(UInt32.max),
                  unpackedSize < Int(UInt32.max), bytes.u16(cursor + 34) == 0 else {
                throw MapFileError.invalidArchive
            }
            let localNameSize = Int(bytes.u16(offset + 26))
            let payload = offset + 30 + localNameSize + Int(bytes.u16(offset + 28))
            let rawName = bytes[(cursor + 46)..<(cursor + 46 + nameSize)]
            guard payload + packedSize <= directoryOffset, localNameSize == nameSize,
                  bytes[(offset + 30)..<(offset + 30 + localNameSize)] == rawName else {
                throw MapFileError.invalidArchive
            }
            guard let name = String(data: rawName, encoding: .utf8) ?? String(data: rawName, encoding: .isoLatin1),
                  seen.insert(name).inserted else { throw MapFileError.invalidArchive }
            entries.append(Entry(
                name: name, header: Data(bytes[cursor..<next]), localOffset: offset,
                packedSize: packedSize, unpackedSize: unpackedSize, flags: bytes.u16(cursor + 8),
                method: bytes.u16(cursor + 10), checksum: bytes.u32(cursor + 16)
            ))
            cursor = next
        }

        let localEntries = entries.sorted { $0.localOffset < $1.localOffset }
        var previousEnd = 0
        for entry in localEntries {
            let offset = entry.localOffset
            guard offset >= previousEnd else { throw MapFileError.invalidArchive }
            previousEnd = offset + 30 + Int(bytes.u16(offset + 26))
                + Int(bytes.u16(offset + 28)) + entry.packedSize
        }

        self.bytes = bytes
        self.entries = entries
        self.directoryOffset = directoryOffset
        self.comment = Data(bytes[(end + 22)...])
    }

    func read(_ name: String, limit: Int) throws -> Data? {
        guard let entry = entries.first(where: { $0.name == name }) else { return nil }
        guard entry.flags & 1 == 0 else { throw MapFileError.encrypted }
        guard entry.unpackedSize <= limit else { throw MapFileError.oversized }

        let offset = entry.localOffset
        let start = offset + 30 + Int(bytes.u16(offset + 26)) + Int(bytes.u16(offset + 28))
        let input = bytes[start..<(start + entry.packedSize)]
        let result: Data
        switch entry.method {
        case 0:
            guard entry.packedSize == entry.unpackedSize else { throw MapFileError.invalidArchive }
            result = Data(input)
        case 8:
            var contents = Data(count: max(1, entry.unpackedSize))
            var stream = z_stream()
            guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw MapFileError.invalidArchive
            }
            defer { inflateEnd(&stream) }
            let status = input.withUnsafeBytes { source in
                contents.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
                    stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                    stream.avail_in = uInt(source.count)
                    stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(destination.count)
                    return inflate(&stream, Z_FINISH)
                }
            }
            guard status == Z_STREAM_END, Int(stream.total_out) == entry.unpackedSize else {
                throw MapFileError.invalidArchive
            }
            if entry.unpackedSize == 0 { contents.removeAll() }
            result = contents
        default:
            throw MapFileError.unsupportedArchive
        }
        guard result.zipCRC == entry.checksum else { throw MapFileError.invalidArchive }
        return result
    }

    static func write(replacing replacements: [String: Data], removing removed: Set<String> = [], in original: ZipArchive? = nil) throws -> Data {
        var result = Data()
        var central = Data()
        var count = 0
        if let original {
            let sorted = original.entries.sorted { $0.localOffset < $1.localOffset }
            for (index, entry) in sorted.enumerated() where replacements[entry.name] == nil && !removed.contains(entry.name) {
                let start = entry.localOffset
                let end = index + 1 < sorted.count ? sorted[index + 1].localOffset : original.directoryOffset
                guard result.count < Int(UInt32.max) else { throw MapFileError.oversized }
                var header = entry.header
                header.replaceSubrange(42..<46, with: Data(littleEndian: UInt32(result.count)))
                central.append(header)
                result.append(contentsOf: original.bytes[start..<end])
                count += 1
            }
        }

        for (name, content) in replacements.sorted(by: { $0.key < $1.key }) {
            let nameData = Data(name.utf8)
            guard nameData.count <= Int(UInt16.max),
                  content.count < Int(UInt32.max), result.count < Int(UInt32.max) else {
                throw MapFileError.oversized
            }
            let offset = UInt32(result.count)
            let isLargeAttachment = name.hasPrefix("attachments/") && content.count > 32 * 1024 * 1024
            let compressed = isLargeAttachment ? nil : content.deflateForZip()
            let useCompression = compressed.map { $0.count < content.count } ?? false
            let payload = useCompression ? (compressed ?? content) : content

            var fields = Data()
            fields.appendLE(UInt16(20))
            fields.appendLE(UInt16(0x0800))
            fields.appendLE(UInt16(useCompression ? 8 : 0))
            fields.appendLE(UInt16(0))
            fields.appendLE(UInt16(0x0021))
            fields.appendLE(content.zipCRC)
            fields.appendLE(UInt32(payload.count))
            fields.appendLE(UInt32(content.count))
            fields.appendLE(UInt16(nameData.count))
            fields.appendLE(UInt16(0))

            result.appendLE(UInt32(0x04034b50))
            result.append(fields)
            result.append(nameData)
            result.append(payload)

            central.appendLE(UInt32(0x02014b50))
            central.appendLE(UInt16(20))
            central.append(fields)
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt32(0))
            central.appendLE(offset)
            central.append(nameData)
            count += 1
        }

        guard count < 65_535, result.count + central.count < Int(UInt32.max) else {
            throw MapFileError.oversized
        }
        let centralStart = UInt32(result.count)
        result.append(central)
        result.appendLE(UInt32(0x06054b50))
        result.appendLE(UInt16(0))
        result.appendLE(UInt16(0))
        result.appendLE(UInt16(count))
        result.appendLE(UInt16(count))
        result.appendLE(UInt32(central.count))
        result.appendLE(centralStart)
        let comment = original?.comment ?? Data()
        result.appendLE(UInt16(comment.count))
        result.append(comment)
        return result
    }
}

private extension Data {
    init<T: FixedWidthInteger>(littleEndian: T) {
        var value = littleEndian.littleEndian
        self = Swift.withUnsafeBytes(of: &value) { Data($0) }
    }

    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        append(Data(littleEndian: value))
    }

    func u16(_ offset: Int) -> UInt16 {
        withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }

    func u32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    var zipCRC: UInt32 {
        withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
    }

    func deflateForZip() -> Data? {
        guard count >= 64 else { return nil }
        let capacity = compressBound(uLong(count))
        var destinationLength = capacity
        var compressed = Data(count: Int(capacity))
        let status = withUnsafeBytes { source in
            compressed.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
                compress2(destination.bindMemory(to: Bytef.self).baseAddress, &destinationLength,
                          source.bindMemory(to: Bytef.self).baseAddress, uLong(source.count), Z_DEFAULT_COMPRESSION)
            }
        }
        guard status == Z_OK, destinationLength >= 6 else { return nil }
        return Data(compressed[2..<(Int(destinationLength) - 4)])
    }
}
