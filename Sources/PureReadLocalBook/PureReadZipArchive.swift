import Foundation
import zlib

/// 轻量级纯 Swift + 系统 zlib ZIP 读写器（带流式解压字节上限防 Zip Bomb 与路径穿越校验）。
public enum PureReadZipError: Error, LocalizedError, Sendable {
    case invalidArchive(String)
    case unsupportedCompression(UInt16)
    case decompressionFailed(Int32)
    case decompressionLimitExceeded(Int)
    case unsafeEntryPath(String)
    case compressionFailed(Int32)
    case entryNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let msg): return "无效的 ZIP 归档：\(msg)"
        case .unsupportedCompression(let method): return "不支持的 ZIP 压缩方式：\(method)"
        case .decompressionFailed(let code): return "ZIP 解压失败（zlib \(code)）"
        case .decompressionLimitExceeded(let limit): return "ZIP 解压内容超过安全体积上限（\(limit / (1024 * 1024)) MB）"
        case .unsafeEntryPath(let path): return "检测到不安全的归档路径：\(path)"
        case .compressionFailed(let code): return "ZIP 压缩失败（zlib \(code)）"
        case .entryNotFound(let name): return "归档中未找到条目：\(name)"
        }
    }
}

public struct PureReadZipEntry: Sendable, Hashable {
    public let path: String
    public let compressionMethod: UInt16
    public let compressedSize: UInt32
    public let uncompressedSize: UInt32
    public let crc32: UInt32
    public let localHeaderOffset: UInt32
    public var isDirectory: Bool { path.hasSuffix("/") }
}

public final class PureReadZipArchive: Sendable {
    private let data: Data
    public let entries: [PureReadZipEntry]
    private let entryMap: [String: PureReadZipEntry]

    public init(data: Data) throws {
        self.data = data
        let parsed = try Self.parseCentralDirectory(from: data)
        self.entries = parsed
        var map: [String: PureReadZipEntry] = [:]
        for item in parsed {
            map[item.path] = item
        }
        self.entryMap = map
    }

    public convenience init(url: URL) throws {
        let data = try Data(contentsOf: url)
        try self.init(data: data)
    }

    public func entry(named path: String) -> PureReadZipEntry? {
        let normalized = path
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let exact = entryMap[normalized] {
            return exact
        }
        if let ci = entries.first(where: { $0.path.caseInsensitiveCompare(normalized) == .orderedSame }) {
            return ci
        }
        let lowerTarget = normalized.lowercased()
        return entries.first { entry in
            guard !entry.isDirectory, !entry.path.contains("__MACOSX") else { return false }
            let lower = entry.path.lowercased()
            return lower == lowerTarget || lower.hasSuffix("/" + lowerTarget)
        }
    }

    /// 返回压缩包中所有匹配该文件名（含根路径及任意子目录）的非目录条目。
    public func entries(named fileName: String) -> [PureReadZipEntry] {
        let normalized = fileName
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        guard !normalized.isEmpty else { return [] }
        return entries.filter { entry in
            guard !entry.isDirectory, !entry.path.contains("__MACOSX") else { return false }
            let lower = entry.path.replacingOccurrences(of: "\\", with: "/").lowercased()
            return lower == normalized || lower.hasSuffix("/" + normalized)
        }
    }

    public func data(forPath path: String) throws -> Data {
        guard let found = entry(named: path) else {
            throw PureReadZipError.entryNotFound(path)
        }
        return try extract(found)
    }

    public static let defaultMaxEntryBytes: Int = 64 * 1024 * 1024

    public func extract(_ entry: PureReadZipEntry, maxBytes: Int = PureReadZipArchive.defaultMaxEntryBytes) throws -> Data {
        let segments = entry.path.replacingOccurrences(of: "\\", with: "/").split(separator: "/")
        if entry.path.hasPrefix("/") || segments.contains("..") {
            throw PureReadZipError.unsafeEntryPath(entry.path)
        }
        let base = Int(entry.localHeaderOffset)
        guard base + 30 <= data.count else {
            throw PureReadZipError.invalidArchive("本地文件头越界")
        }
        let sig = Self.readUInt32(data, at: base)
        guard sig == 0x04034B50 else {
            throw PureReadZipError.invalidArchive("本地文件头签名错误")
        }
        let nameLen = Int(Self.readUInt16(data, at: base + 26))
        let extraLen = Int(Self.readUInt16(data, at: base + 28))
        let payloadStart = base + 30 + nameLen + extraLen
        let payloadEnd = payloadStart + Int(entry.compressedSize)
        guard payloadEnd <= data.count else {
            throw PureReadZipError.invalidArchive("压缩数据越界")
        }
        let compressed = data.subdata(in: payloadStart..<payloadEnd)
        switch entry.compressionMethod {
        case 0:
            guard compressed.count <= maxBytes else {
                throw PureReadZipError.decompressionLimitExceeded(maxBytes)
            }
            return compressed
        case 8:
            return try Self.inflateRawDeflate(compressed, expectedSize: Int(entry.uncompressedSize), maxBytes: maxBytes)
        default:
            throw PureReadZipError.unsupportedCompression(entry.compressionMethod)
        }
    }

    /// 创建标准 ZIP 归档字节流（支持 deflate 压缩，可用于备份与导出）。
    public static func createArchive(files: [(path: String, data: Data)], compress: Bool = true) throws -> Data {
        try createArchive(files: files.map { (path: $0.path, data: $0.data, compress: compress) })
    }

    /// 创建标准 ZIP 归档字节流，支持按条目单独控制压缩策略（如 EPUB 规范要求 `mimetype` 作为首个未压缩条目写入）。
    public static func createArchive(files: [(path: String, data: Data, compress: Bool)]) throws -> Data {
        var archive = Data()
        var centralDir = Data()
        var count: UInt16 = 0

        for file in files {
            let nameData = Data(file.path.utf8)
            let raw = file.data
            let crc = computeCRC32(raw)
            let method: UInt16
            let payload: Data
            if file.compress && !raw.isEmpty {
                payload = try deflateRaw(raw)
                method = 8
            } else {
                payload = raw
                method = 0
            }

            let localOffset = UInt32(archive.count)
            // Local file header
            appendUInt32(&archive, 0x04034B50)
            appendUInt16(&archive, 20)
            appendUInt16(&archive, 0x0800) // UTF-8
            appendUInt16(&archive, method)
            appendUInt16(&archive, 0)
            appendUInt16(&archive, 0)
            appendUInt32(&archive, crc)
            appendUInt32(&archive, UInt32(payload.count))
            appendUInt32(&archive, UInt32(raw.count))
            appendUInt16(&archive, UInt16(nameData.count))
            appendUInt16(&archive, 0)
            archive.append(nameData)
            archive.append(payload)

            // Central directory header
            appendUInt32(&centralDir, 0x02014B50)
            appendUInt16(&centralDir, 20)
            appendUInt16(&centralDir, 20)
            appendUInt16(&centralDir, 0x0800)
            appendUInt16(&centralDir, method)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt32(&centralDir, crc)
            appendUInt32(&centralDir, UInt32(payload.count))
            appendUInt32(&centralDir, UInt32(raw.count))
            appendUInt16(&centralDir, UInt16(nameData.count))
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt32(&centralDir, 0)
            appendUInt32(&centralDir, localOffset)
            centralDir.append(nameData)

            count &+= 1
        }

        let cdOffset = UInt32(archive.count)
        archive.append(centralDir)

        // End of Central Directory (EOCD)
        appendUInt32(&archive, 0x06054B50)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, count)
        appendUInt16(&archive, count)
        appendUInt32(&archive, UInt32(centralDir.count))
        appendUInt32(&archive, cdOffset)
        appendUInt16(&archive, 0)

        return archive
    }

    // MARK: - Central Directory Parser

    private static func parseCentralDirectory(from data: Data) throws -> [PureReadZipEntry] {
        guard data.count >= 22 else {
            throw PureReadZipError.invalidArchive("文件长度不足")
        }
        let maxComment = min(data.count - 22, 65535)
        let searchStart = data.count - 22 - maxComment
        var eocdOffset: Int?
        var pos = data.count - 22
        while pos >= searchStart {
            if readUInt32(data, at: pos) == 0x06054B50 {
                eocdOffset = pos
                break
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else {
            throw PureReadZipError.invalidArchive("未找到中央目录结束标记")
        }

        let totalEntries = Int(readUInt16(data, at: eocd + 10))
        let cdOffset = Int(readUInt32(data, at: eocd + 16))
        guard cdOffset <= data.count else {
            throw PureReadZipError.invalidArchive("中央目录偏移越界")
        }

        var entries: [PureReadZipEntry] = []
        entries.reserveCapacity(totalEntries)
        var cursor = cdOffset
        while cursor + 46 <= data.count && readUInt32(data, at: cursor) == 0x02014B50 {
            let flags = readUInt16(data, at: cursor + 8)
            let method = readUInt16(data, at: cursor + 10)
            let crc = readUInt32(data, at: cursor + 16)
            var compSize = readUInt32(data, at: cursor + 20)
            var uncompSize = readUInt32(data, at: cursor + 24)
            let nameLen = Int(readUInt16(data, at: cursor + 28))
            let extraLen = Int(readUInt16(data, at: cursor + 30))
            let commentLen = Int(readUInt16(data, at: cursor + 32))
            var localHeaderOffset = readUInt32(data, at: cursor + 42)
            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            let extraEnd = nameEnd + extraLen
            guard extraEnd <= data.count else { break }

            // 解析 ZIP64 扩展字段（0x0001），兼容大偏移或流式生成器
            if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localHeaderOffset == 0xFFFF_FFFF {
                var ePos = nameEnd
                while ePos + 4 <= extraEnd {
                    let headerID = readUInt16(data, at: ePos)
                    let blockSize = Int(readUInt16(data, at: ePos + 2))
                    let blockStart = ePos + 4
                    let blockEnd = blockStart + blockSize
                    if headerID == 0x0001, blockEnd <= extraEnd {
                        var fPos = blockStart
                        if uncompSize == 0xFFFF_FFFF, fPos + 8 <= blockEnd {
                            uncompSize = UInt32(clamping: readUInt64(data, at: fPos))
                            fPos += 8
                        }
                        if compSize == 0xFFFF_FFFF, fPos + 8 <= blockEnd {
                            compSize = UInt32(clamping: readUInt64(data, at: fPos))
                            fPos += 8
                        }
                        if localHeaderOffset == 0xFFFF_FFFF, fPos + 8 <= blockEnd {
                            localHeaderOffset = UInt32(clamping: readUInt64(data, at: fPos))
                        }
                        break
                    }
                    ePos = blockEnd
                }
            }

            let rawName = data.subdata(in: nameStart..<nameEnd)
            let path = decodeEntryPath(rawName, isUTF8Flagged: (flags & 0x0800) != 0)
                .replacingOccurrences(of: "\\", with: "/")
            entries.append(PureReadZipEntry(
                path: path,
                compressionMethod: method,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                crc32: crc,
                localHeaderOffset: localHeaderOffset
            ))
            cursor = extraEnd + commentLen
            if totalEntries != 0xFFFF && entries.count >= totalEntries { break }
        }
        return entries
    }

    private static func decodeEntryPath(_ raw: Data, isUTF8Flagged: Bool) -> String {
        if let utf8 = String(data: raw, encoding: .utf8) {
            return utf8
        }
        if !isUTF8Flagged {
            let gb18030 = String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                )
            )
            if let gbk = String(data: raw, encoding: gb18030) {
                return gbk
            }
        }
        return String(decoding: raw, as: UTF8.self)
    }

    // MARK: - Raw Deflate / Inflate (zlib)

    private static func inflateRawDeflate(_ input: Data, expectedSize: Int, maxBytes: Int) throws -> Data {
        if input.isEmpty { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw PureReadZipError.decompressionFailed(initStatus)
        }
        defer { inflateEnd(&stream) }

        let initialCap = min(max(expectedSize, input.count * 2), min(maxBytes, 4 * 1024 * 1024))
        var output = Data(capacity: initialCap)
        let chunkSize = 16384
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var exceededLimit = false

        let result: Int32 = input.withUnsafeBytes { rawInput in
            guard let base = rawInput.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(input.count)

            var status: Int32 = Z_OK
            while status == Z_OK {
                status = buffer.withUnsafeMutableBytes { rawOut in
                    guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else { return Z_MEM_ERROR }
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunkSize)
                    let step = inflate(&stream, Z_NO_FLUSH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0 {
                        if output.count + produced > maxBytes {
                            exceededLimit = true
                            return Z_DATA_ERROR
                        }
                        output.append(outBase, count: produced)
                    }
                    return step
                }
            }
            return status
        }

        if exceededLimit {
            throw PureReadZipError.decompressionLimitExceeded(maxBytes)
        }
        if result == Z_BUF_ERROR && expectedSize > 0 && output.count == expectedSize {
            return output
        }
        guard result == Z_STREAM_END || result == Z_OK else {
            throw PureReadZipError.decompressionFailed(result)
        }
        return output
    }

    private static func deflateRaw(_ input: Data) throws -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw PureReadZipError.compressionFailed(initStatus)
        }
        defer { deflateEnd(&stream) }

        var output = Data(capacity: max(64, input.count / 2))
        let chunkSize = 16384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let result: Int32 = input.withUnsafeBytes { rawInput in
            guard let base = rawInput.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(input.count)

            var status: Int32 = Z_OK
            while status == Z_OK {
                status = buffer.withUnsafeMutableBytes { rawOut in
                    guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else { return Z_MEM_ERROR }
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunkSize)
                    let step = deflate(&stream, Z_FINISH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0 {
                        output.append(outBase, count: produced)
                    }
                    return step
                }
            }
            return status
        }

        guard result == Z_STREAM_END else {
            throw PureReadZipError.compressionFailed(result)
        }
        return output
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, base, uInt(data.count)))
        }
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32(data, at: offset))
        let hi = UInt64(readUInt32(data, at: offset + 4))
        return lo | (hi << 32)
    }

    private static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
