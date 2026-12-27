import Compression
import Foundation

struct BadBook: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

private let crcTable: [UInt32] = (0..<256).map { i in
    (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
}

func crc32(_ data: Data) -> UInt32 {
    crcTable.withUnsafeBufferPointer { t in
        data.withUnsafeBytes { raw in
            ~raw.reduce(~UInt32(0)) { t[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
        }
    }
}

/// Reads ordinary (non-ZIP64, unencrypted) archives, which covers EPUB files.
final class ZipReader {
    struct Entry {
        let name: String, rawName: Data
        let flags, method, time, date: UInt16
        let crc: UInt32
        let packed, size, offset: Int
    }
    let data: Data
    private(set) var entries: [Entry] = []
    private var index: [String: Int] = [:]
    static let broken = BadBook("not a readable EPUB")

    init(_ url: URL) throws {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard let d = try? Data(contentsOf: url, options: size > 64 << 20 ? .mappedIfSafe : []), d.count >= 22 else {
            throw Self.broken
        }
        data = d
        let floor = max(0, d.count - 22 - 65535)
        guard let end = stride(from: d.count - 22, through: floor, by: -1).first(where: {
            d[$0] == 0x50 && d[$0 + 1] == 0x4B && d[$0 + 2] == 5 && d[$0 + 3] == 6
        }) else { throw Self.broken }
        var at = Int(try u32(end + 16))
        for _ in 0..<Int(try u16(end + 10)) {
            guard try u32(at) == 0x0201_4B50 else { throw Self.broken }
            let n = Int(try u16(at + 28)), skip = Int(try u16(at + 30)) + Int(try u16(at + 32))
            let raw = try slice(at + 46, n)
            let name = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
            let e = Entry(name: name, rawName: raw, flags: try u16(at + 8), method: try u16(at + 10),
                          time: try u16(at + 12), date: try u16(at + 14), crc: try u32(at + 16),
                          packed: Int(try u32(at + 20)), size: Int(try u32(at + 24)), offset: Int(try u32(at + 42)))
            if index[name] == nil { index[name] = entries.count }
            entries.append(e)
            at += 46 + n + skip
        }
    }

    private func slice(_ at: Int, _ n: Int) throws -> Data {
        guard at >= 0, n >= 0, at <= data.count, n <= data.count - at else { throw Self.broken }
        return data.subdata(in: at..<at + n)
    }
    private func u16(_ at: Int) throws -> UInt16 {
        guard at >= 0, at + 2 <= data.count else { throw Self.broken }
        return UInt16(data[at]) | UInt16(data[at + 1]) << 8
    }
    private func u32(_ at: Int) throws -> UInt32 { UInt32(try u16(at)) | UInt32(try u16(at + 2)) << 16 }

    func entry(_ name: String) -> Entry? { index[name].map { entries[$0] } }

    func packedBytes(_ e: Entry) throws -> Data {
        guard try u32(e.offset) == 0x0403_4B50 else { throw Self.broken }
        return try slice(e.offset + 30 + Int(try u16(e.offset + 26)) + Int(try u16(e.offset + 28)), e.packed)
    }

    func extract(_ e: Entry, limit: Int) throws -> Data {
        if e.flags & 1 == 1 { throw BadBook("copy-protected (encrypted)") }
        if e.size > limit { throw BadBook("oversized file in EPUB") }
        let packed = try packedBytes(e)
        var out = packed
        if e.method == 8 {
            out = Data(count: e.size)
            if e.size > 0 {
                let n = out.withUnsafeMutableBytes { o in packed.withUnsafeBytes { p -> Int in
                    guard let src = p.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, e.size, src, packed.count,
                                                     nil, COMPRESSION_ZLIB)
                } }
                if n != e.size { throw Self.broken }
            }
        } else if e.method != 0 {
            throw Self.broken
        }
        if out.count != e.size || crc32(out) != e.crc { throw Self.broken }
        return out
    }
}

final class ZipWriter {
    private let file: FileHandle
    private var central = Data(), count = 0, offset = 0

    init(_ url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw BadBook("Could not save the book") }
        file = try FileHandle(forWritingTo: url)
    }

    func add(_ name: String, _ data: Data, store: Bool = false) throws {
        var method: UInt16 = 0, body = data
        if !store && !data.isEmpty {
            var out = Data(count: data.count)
            let n = out.withUnsafeMutableBytes { o in data.withUnsafeBytes { s in
                compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          s.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            } }
            if n > 0 && n < data.count { body = out.prefix(n); method = 8 }  // 0 means it would not shrink
        }
        try write(Data(name.utf8), 0x800, method, 0, 0x21, crc32(data), body, data.count)
    }

    /// Copies an entry without recompressing it.
    func copy(_ e: ZipReader.Entry, from r: ZipReader) throws {
        try write(e.rawName, e.flags & ~8, e.method, e.time, e.date, e.crc, try r.packedBytes(e), e.size)
    }

    private func write(_ name: Data, _ flags: UInt16, _ method: UInt16, _ time: UInt16, _ date: UInt16,
                       _ crc: UInt32, _ body: Data, _ size: Int) throws {
        guard offset + body.count + name.count + 30 < Int(UInt32.max), size < Int(UInt32.max), count < 65535 else {
            throw BadBook("This book is too large")
        }
        var common = Data()
        common.le(UInt16(20)); common.le(flags); common.le(method); common.le(time); common.le(date)
        common.le(crc); common.le(UInt32(body.count)); common.le(UInt32(size)); common.le(UInt16(name.count)); common.le(UInt16(0))
        var local = Data()
        local.le(UInt32(0x0403_4B50)); local += common; local += name
        central.le(UInt32(0x0201_4B50)); central.le(UInt16(20)); central += common
        central.le(UInt16(0)); central.le(UInt16(0)); central.le(UInt16(0)); central.le(UInt32(0)); central.le(UInt32(offset))
        central += name
        try file.write(contentsOf: local)
        try file.write(contentsOf: body)
        offset += local.count + body.count
        count += 1
    }

    func finish() throws {
        var end = central
        end.le(UInt32(0x0605_4B50)); end.le(UInt16(0)); end.le(UInt16(0)); end.le(UInt16(count)); end.le(UInt16(count))
        end.le(UInt32(central.count)); end.le(UInt32(offset)); end.le(UInt16(0))
        try file.write(contentsOf: end)
        try file.close()
    }
}

private extension Data {
    mutating func le<T: FixedWidthInteger>(_ v: T) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
