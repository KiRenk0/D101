import Foundation
import zlib

/// 轻量级 RFC 1950/1951 ZIP 读写器（仅依赖系统 `zlib`，零第三方包）。
public enum ZipUtil {
    public struct Entry {
        public let name: String
        public let data: Data
        public init(name: String, data: Data) {
            self.name = name
            self.data = data
        }
    }

    public static func inflateRaw(_ compressed: Data, expectedSize: Int, maxSize: Int) throws -> Data {
        if expectedSize > maxSize { throw CocError("压缩文件条目过大") }
        if compressed.isEmpty { return Data() }
        var stream = z_stream()
        let initRes = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initRes == Z_OK else { throw CocError("解压初始化失败") }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(min(max(expectedSize, 1024), 1024 * 1024))
        let chunkSize = 65536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let rc: Int32 = compressed.withUnsafeBytes { rawIn in
            guard let base = rawIn.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: base)
            stream.avail_in = uInt(compressed.count)
            while true {
                let status: Int32 = chunk.withUnsafeMutableBufferPointer { buf in
                    stream.next_out = buf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxSize { return Z_MEM_ERROR }
                    output.append(chunk, count: produced)
                }
                if status == Z_STREAM_END { return Z_OK }
                if status != Z_OK { return status }
            }
        }
        guard rc == Z_OK else {
            throw CocError(rc == Z_MEM_ERROR ? "文件过大" : "解压失败")
        }
        return output
    }

    public static func deflateRaw(_ input: Data) throws -> Data {
        if input.isEmpty { return Data() }
        var stream = z_stream()
        let initRes = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initRes == Z_OK else { throw CocError("压缩初始化失败") }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 65536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let rc: Int32 = input.withUnsafeBytes { rawIn in
            guard let base = rawIn.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: base)
            stream.avail_in = uInt(input.count)
            while true {
                let status: Int32 = chunk.withUnsafeMutableBufferPointer { buf in
                    stream.next_out = buf.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { output.append(chunk, count: produced) }
                if status == Z_STREAM_END { return Z_OK }
                if status != Z_OK { return status }
            }
        }
        guard rc == Z_OK else { throw CocError("压缩失败") }
        return output
    }

    public static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, ptr, uInt(data.count)))
        }
    }

    private static func readU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func appendU16(_ out: inout Data, _ v: UInt16) {
        out.append(UInt8(v & 0xFF))
        out.append(UInt8((v >> 8) & 0xFF))
    }

    private static func appendU32(_ out: inout Data, _ v: UInt32) {
        out.append(UInt8(v & 0xFF))
        out.append(UInt8((v >> 8) & 0xFF))
        out.append(UInt8((v >> 16) & 0xFF))
        out.append(UInt8((v >> 24) & 0xFF))
    }

    /// 读取 ZIP 中的目标条目（优先使用 Central Directory，支持流式条目和数据描述符）。
    public static func unzip(_ data: Data, maxEntrySize: Int = 64 * 1024 * 1024, maxTotalSize: Int = 256 * 1024 * 1024, filter: (String) -> Bool) throws -> [String: Data] {
        let bytes = [UInt8](data)
        if bytes.count < 22 { return [:] }

        // 查找 End of Central Directory (EOCD)
        let minOffset = max(0, bytes.count - 65557)
        var eocdOffset = -1
        var p = bytes.count - 22
        while p >= minOffset {
            if bytes[p] == 0x50 && bytes[p + 1] == 0x4B && bytes[p + 2] == 0x05 && bytes[p + 3] == 0x06 {
                eocdOffset = p
                break
            }
            p -= 1
        }
        guard eocdOffset >= 0 else { return [:] }

        let totalEntries = Int(readU16(bytes, eocdOffset + 10))
        let cdOffset = Int(readU32(bytes, eocdOffset + 16))
        if cdOffset < 0 || cdOffset >= bytes.count { return [:] }

        var out: [String: Data] = [:]
        var cursor = cdOffset
        var totalDecoded = 0

        for _ in 0..<totalEntries {
            guard cursor + 46 <= bytes.count else { break }
            guard readU32(bytes, cursor) == 0x02014B50 else { break }
            let method = readU16(bytes, cursor + 10)
            let compSize = Int(readU32(bytes, cursor + 20))
            let uncompSize = Int(readU32(bytes, cursor + 24))
            let nameLen = Int(readU16(bytes, cursor + 28))
            let extraLen = Int(readU16(bytes, cursor + 30))
            let commentLen = Int(readU16(bytes, cursor + 32))
            let localOffset = Int(readU32(bytes, cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= bytes.count else { break }
            let name = String(bytes: bytes[nameStart..<nameEnd], encoding: .utf8)
                ?? String(bytes: bytes[nameStart..<nameEnd], encoding: .isoLatin1)
                ?? ""
            cursor = nameEnd + extraLen + commentLen

            guard filter(name) else { continue }
            guard localOffset + 30 <= bytes.count, readU32(bytes, localOffset) == 0x04034B50 else {
                throw CocError("ZIP 条目损坏：\(name)")
            }
            let localNameLen = Int(readU16(bytes, localOffset + 26))
            let localExtraLen = Int(readU16(bytes, localOffset + 28))
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compSize
            guard dataEnd <= bytes.count else {
                throw CocError("ZIP 数据越界：\(name)")
            }
            let slice = data.subdata(in: dataStart..<dataEnd)
            let decoded: Data
            if method == 0 {
                if slice.count > maxEntrySize { throw CocError("文件过大") }
                decoded = slice
            } else if method == 8 {
                decoded = try inflateRaw(slice, expectedSize: uncompSize, maxSize: maxEntrySize)
            } else {
                throw CocError("不支持的 ZIP 压缩方式：\(method)")
            }
            totalDecoded += decoded.count
            if totalDecoded > maxTotalSize { throw CocError("文件过大") }
            out[name] = decoded
        }
        return out
    }

    /// 创建标准 ZIP 文件。
    public static func zip(_ entries: [Entry]) throws -> Data {
        var body = Data()
        var centralDir = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let compressed = try deflateRaw(entry.data)
            let useStore = compressed.count >= entry.data.count
            let payload = useStore ? entry.data : compressed
            let method: UInt16 = useStore ? 0 : 8
            let localOffset = UInt32(body.count)

            // Local file header
            appendU32(&body, 0x04034B50)
            appendU16(&body, 20)
            appendU16(&body, 0x0800) // UTF-8
            appendU16(&body, method)
            appendU16(&body, 0)
            appendU16(&body, 0)
            appendU32(&body, crc)
            appendU32(&body, UInt32(payload.count))
            appendU32(&body, UInt32(entry.data.count))
            appendU16(&body, UInt16(nameData.count))
            appendU16(&body, 0)
            body.append(nameData)
            body.append(payload)

            // Central directory header
            appendU32(&centralDir, 0x02014B50)
            appendU16(&centralDir, 20)
            appendU16(&centralDir, 20)
            appendU16(&centralDir, 0x0800) // UTF-8
            appendU16(&centralDir, method)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU32(&centralDir, crc)
            appendU32(&centralDir, UInt32(payload.count))
            appendU32(&centralDir, UInt32(entry.data.count))
            appendU16(&centralDir, UInt16(nameData.count))
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU32(&centralDir, 0)
            appendU32(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(body.count)
        let cdSize = UInt32(centralDir.count)
        var out = body
        out.append(centralDir)

        // End of central directory
        appendU32(&out, 0x06054B50)
        appendU16(&out, 0)
        appendU16(&out, 0)
        appendU16(&out, UInt16(entries.count))
        appendU16(&out, UInt16(entries.count))
        appendU32(&out, cdSize)
        appendU32(&out, cdOffset)
        appendU16(&out, 0)
        return out
    }
}
