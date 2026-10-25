import Compression
import Foundation

struct ZipError: LocalizedError, Sendable {
    var message: String
    var errorDescription: String? { message }
}

/// A read-only ZIP reader for EPUB and CBZ files. Entries are read straight into memory by name, never extracted to
/// disk, so a hostile archive can't write outside anything. Sizes are checked before anything is allocated.
final class ZipArchive: @unchecked Sendable {
    struct Entry: Sendable {
        var name: String
        var method: UInt16
        var flags: UInt16
        var compressedSize: UInt64
        var size: UInt64
        var offset: UInt64
        var isDirectory: Bool { name.hasSuffix("/") }
    }

    static let maxEntries = 50_000
    static let maxEntrySize = 256 * 1024 * 1024

    let url: URL
    private let data: Data
    let entries: [Entry]
    private let index: [String: Int]
    private let lowered: [String: Int]

    init(url: URL) throws {
        self.url = url
        let mapped: Data
        do { mapped = try Data(contentsOf: url, options: .alwaysMapped) } catch { throw ZipError(message: "The file couldn't be opened: \(error.localizedDescription)") }
        data = mapped
        let parsed = try Self.readDirectory(mapped)
        entries = parsed
        var exact: [String: Int] = [:], folded: [String: Int] = [:]
        for (i, e) in parsed.enumerated() { exact[e.name] = i; folded[e.name.lowercased()] = i }
        index = exact; lowered = folded
    }

    // MARK: Directory

    private static func u16(_ d: Data, _ o: Int) -> UInt16? {
        guard o >= 0, o + 2 <= d.count else { return nil }
        return d.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt16.self)) }
    }
    private static func u32(_ d: Data, _ o: Int) -> UInt32? {
        guard o >= 0, o + 4 <= d.count else { return nil }
        return d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt32.self)) }
    }
    private static func u64(_ d: Data, _ o: Int) -> UInt64? {
        guard o >= 0, o + 8 <= d.count else { return nil }
        return d.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt64.self)) }
    }

    private static func readDirectory(_ d: Data) throws -> [Entry] {
        guard d.count >= 22 else { throw ZipError(message: "This isn't a valid archive (too small).") }
        // The end-of-central-directory record sits in the last 64 KB.
        var eocd = -1
        var i = d.count - 22
        let floor = max(0, d.count - 22 - 65_535)
        while i >= floor {
            if u32(d, i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0, let count16 = u16(d, eocd + 10), let size32 = u32(d, eocd + 12), let off32 = u32(d, eocd + 16) else {
            throw ZipError(message: "This isn't a valid ZIP-based book (no directory found).")
        }
        var count = UInt64(count16), cdOffset = UInt64(off32), cdSize = UInt64(size32)
        if (count16 == 0xFFFF || off32 == 0xFFFFFFFF), eocd >= 20, u32(d, eocd - 20) == 0x07064b50, let z64 = u64(d, eocd - 12),
           z64 < UInt64(d.count), u32(d, Int(z64)) == 0x06064b50, let c = u64(d, Int(z64) + 32), let s = u64(d, Int(z64) + 40), let o = u64(d, Int(z64) + 48) {
            count = c; cdSize = s; cdOffset = o
        }
        guard count <= UInt64(maxEntries) else { throw ZipError(message: "The archive has too many files (\(count)).") }
        guard cdOffset < UInt64(d.count), cdOffset + cdSize <= UInt64(d.count) else { throw ZipError(message: "The archive directory is damaged.") }
        var entries: [Entry] = []
        entries.reserveCapacity(Int(count))
        var p = Int(cdOffset)
        for _ in 0..<count {
            guard u32(d, p) == 0x02014b50, let flags = u16(d, p + 8), let method = u16(d, p + 10),
                  let cs = u32(d, p + 20), let us = u32(d, p + 24), let nameLen = u16(d, p + 28), let extraLen = u16(d, p + 30),
                  let commentLen = u16(d, p + 32), let lho = u32(d, p + 42), p + 46 + Int(nameLen) + Int(extraLen) <= d.count else {
                throw ZipError(message: "The archive directory is damaged.")
            }
            let nameBytes = d.subdata(in: (p + 46)..<(p + 46 + Int(nameLen)))
            let name = String(data: nameBytes, encoding: .utf8) ?? String(data: nameBytes, encoding: .isoLatin1) ?? ""
            var compressed = UInt64(cs), size = UInt64(us), offset = UInt64(lho)
            // ZIP64 sizes live in an extra field when the 32-bit ones are maxed out.
            var e = p + 46 + Int(nameLen)
            let extraEnd = e + Int(extraLen)
            while e + 4 <= extraEnd {
                guard let id = u16(d, e), let len = u16(d, e + 2) else { break }
                if id == 0x0001 {
                    var q = e + 4
                    if us == 0xFFFFFFFF, let v = u64(d, q) { size = v; q += 8 }
                    if cs == 0xFFFFFFFF, let v = u64(d, q) { compressed = v; q += 8 }
                    if lho == 0xFFFFFFFF, let v = u64(d, q) { offset = v }
                }
                e += 4 + Int(len)
            }
            entries.append(Entry(name: name, method: method, flags: flags, compressedSize: compressed, size: size, offset: offset))
            p += 46 + Int(nameLen) + Int(extraLen) + Int(commentLen)
        }
        return entries
    }

    // MARK: Reading

    func has(_ name: String) -> Bool { index[name] != nil || lowered[name.lowercased()] != nil }

    func entry(_ name: String) -> Entry? {
        (index[name] ?? lowered[name.lowercased()]).map { entries[$0] }
    }

    /// The bytes of one file in the archive.
    func read(_ name: String, maxSize: Int = ZipArchive.maxEntrySize) throws -> Data {
        guard let entry = entry(name) else { throw ZipError(message: "“\(name)” isn't in this book.") }
        return try read(entry, maxSize: maxSize)
    }

    func read(_ entry: Entry, maxSize: Int = ZipArchive.maxEntrySize) throws -> Data {
        if entry.flags & 1 != 0 { throw ZipError(message: "This book is password-protected, which isn't supported.") }
        guard entry.size <= UInt64(maxSize) else { throw ZipError(message: "“\(entry.name)” is larger than \(maxSize / 1_048_576) MB, which is more than the reader will open.") }
        let o = Int(clamping: entry.offset)
        guard Self.u32(data, o) == 0x04034b50, let nameLen = Self.u16(data, o + 26), let extraLen = Self.u16(data, o + 28) else {
            throw ZipError(message: "“\(entry.name)” is damaged inside the archive.")
        }
        let start = o + 30 + Int(nameLen) + Int(extraLen)
        let end = start + Int(clamping: entry.compressedSize)
        guard start >= 0, end >= start, end <= data.count else { throw ZipError(message: "“\(entry.name)” is cut off.") }
        switch entry.method {
        case 0:
            return data.subdata(in: start..<end)
        case 8:
            let expected = Int(entry.size)
            // A tiny stream that claims to be huge is a zip bomb.
            if entry.compressedSize > 0, entry.size / max(entry.compressedSize, 1) > 2000, entry.size > 8 * 1_048_576 { throw ZipError(message: "“\(entry.name)” looks like a decompression bomb, so it wasn't opened.") }
            if expected == 0 { return Data() }
            var out = Data(count: expected)
            let written = out.withUnsafeMutableBytes { dst -> Int in
                data.withUnsafeBytes { src -> Int in
                    guard let d = dst.bindMemory(to: UInt8.self).baseAddress, let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(d, expected, s + start, end - start, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == expected else { throw ZipError(message: "“\(entry.name)” couldn't be unpacked (damaged data).") }
            return out
        default:
            throw ZipError(message: "“\(entry.name)” uses a compression method this reader doesn't support (\(entry.method)).")
        }
    }

    // MARK: Paths

    /// Resolves a reference like `../Text/ch1.xhtml#start` against the folder of the file that mentions it. Returns nil
    /// when it would climb out of the archive.
    static func resolve(_ href: String, relativeTo baseDirectory: String) -> String? {
        let clean = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? href
        let decoded = clean.removingPercentEncoding ?? clean
        var parts: [String] = decoded.hasPrefix("/") ? [] : baseDirectory.split(separator: "/").map(String.init)
        for piece in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if piece == "." { continue }
            if piece == ".." { guard !parts.isEmpty else { return nil }; parts.removeLast() } else { parts.append(String(piece)) }
        }
        return parts.joined(separator: "/")
    }

    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}
