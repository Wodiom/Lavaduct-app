import Compression
import Foundation

/// Reads files out of a zip held in memory: the central directory, then each
/// entry's local header, stored or deflated. Enough for an extension's
/// manifest, locale messages and icons; no zip64, no encryption.
struct SourceZip {
    private struct Entry {
        var method: UInt16
        var compressedSize: Int
        var size: Int
        var localHeader: Int
    }

    private let bytes: Data
    private let entries: [String: Entry]

    /// Nil when `bytes` holds no readable central directory.
    init?(_ bytes: Data) {
        let bytes = bytes.startIndex == 0 ? bytes : bytes.subdata(in: bytes.startIndex..<bytes.endIndex)
        guard let end = SourceZip.endOfCentralDirectory(bytes) else { return nil }
        guard let count = bytes.u16(at: end + 10), let start = bytes.u32(at: end + 16) else { return nil }
        var entries: [String: Entry] = [:]
        var at = Int(start)
        for _ in 0..<Int(count) {
            guard bytes.u32(at: at) == 0x0201_4b50,
                  let method = bytes.u16(at: at + 10),
                  let compressed = bytes.u32(at: at + 20),
                  let size = bytes.u32(at: at + 24),
                  let nameLength = bytes.u16(at: at + 28),
                  let extraLength = bytes.u16(at: at + 30),
                  let commentLength = bytes.u16(at: at + 32),
                  let local = bytes.u32(at: at + 42) else { return nil }
            let nameStart = at + 46
            guard nameStart + Int(nameLength) <= bytes.count else { return nil }
            let nameData = bytes[nameStart..<nameStart + Int(nameLength)]
            let name = String(decoding: nameData, as: UTF8.self)
            if entries[name] == nil {
                entries[name] = Entry(method: method, compressedSize: Int(compressed), size: Int(size), localHeader: Int(local))
            }
            at = nameStart + Int(nameLength) + Int(extraLength) + Int(commentLength)
        }
        self.bytes = bytes
        self.entries = entries
    }

    /// The end-of-central-directory record, searched for from the end past a
    /// comment of up to 64 KB.
    private static func endOfCentralDirectory(_ bytes: Data) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        var at = bytes.count - 22
        while at >= lowest {
            if bytes.u32(at: at) == 0x0605_4b50 { return at }
            at -= 1
        }
        return nil
    }

    /// The entry named exactly `name`, uncompressed; nil when it's missing
    /// or doesn't read.
    func read(_ name: String) -> Data? {
        guard let entry = entries[name],
              bytes.u32(at: entry.localHeader) == 0x0403_4b50,
              let nameLength = bytes.u16(at: entry.localHeader + 26),
              let extraLength = bytes.u16(at: entry.localHeader + 28) else { return nil }
        let start = entry.localHeader + 30 + Int(nameLength) + Int(extraLength)
        guard start + entry.compressedSize <= bytes.count else { return nil }
        let raw = bytes[start..<start + entry.compressedSize]
        switch entry.method {
        case 0:
            return Data(raw)
        case 8:
            return SourceZip.inflate(Data(raw), size: entry.size)
        default:
            return nil
        }
    }

    /// Raw deflate, which is what Compression's ZLIB algorithm decodes.
    private static func inflate(_ data: Data, size: Int) -> Data? {
        if size == 0 { return Data() }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dest.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, size, s, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == size ? out : nil
    }
}

fileprivate extension Data {
    func u16(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        let i = startIndex + offset
        return UInt16(self[i]) | UInt16(self[i + 1]) << 8
    }

    func u32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        let i = startIndex + offset
        return UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }
}
