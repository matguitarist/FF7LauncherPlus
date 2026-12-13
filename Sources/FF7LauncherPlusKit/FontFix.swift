import Compression
import Foundation

/// The current Steam release's `kernel/window.bin` gives m, M, w and W 8 pixels where the font draws 11, so some
/// letters overlap ("Followme"). The fixed files go into a folder the engine reads as a mod, so the player's copy is
/// never changed.
///
/// The idea and the format come from GJ Materia's `FontFix` and `Gzip` (src/mac/launcher/Core.swift, GPL-3.0, by
/// its authors); this is a rewrite that checks every offset and length, so a damaged file gives nil, never a crash.
public enum FontFix {
    /// The font's M, W, m and w.
    public static let wideCodes = [0x2D, 0x37, 0x4D, 0x57]

    /// The file with the four widths fixed, or nil when it can't be read as a window.bin or nothing needs fixing.
    public static func fix(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        func word(_ at: Int) -> Int? {
            guard at >= 0, at + 2 <= bytes.count else { return nil }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8
        }
        // Two sections, then the one that holds the widths: each is a 6-byte header (its size first), then its data.
        var at = 0
        for _ in 0..<2 {
            guard let size = word(at), at + 6 + size <= bytes.count else { return nil }
            at += 6 + size
        }
        guard let size = word(at), at + 6 + size <= bytes.count,
              var widths = Gzip.inflate(Data(bytes[(at + 6)..<(at + 6 + size)])) else { return nil }
        var changed = false
        for code in wideCodes where code < widths.count && widths[code] & 31 == 8 {
            widths[code] = (widths[code] & 0xE0) | 11
            changed = true
        }
        guard changed, let packed = Gzip.deflate(widths), packed.count <= 0xFFFF else { return nil }
        var out = Data(bytes[0..<at])
        out.append(UInt8(packed.count & 0xFF))
        out.append(UInt8(packed.count >> 8))
        out.append(contentsOf: bytes[(at + 2)..<(at + 6)])
        out.append(packed)
        out.append(contentsOf: bytes[(at + 6 + size)...])
        return out
    }
}

/// gzip over the Compression framework's raw deflate, with the CRC-32 checked.
enum Gzip {
    /// The most a window.bin's widths can hold: far above the real size, so a lying trailer can't ask for gigabytes.
    static let maxSize = 1 << 20

    static func inflate(_ data: Data) -> [UInt8]? {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        guard flags & 0xE0 == 0 else { return nil }
        var at = 10
        if flags & 4 != 0 {
            guard at + 2 <= count else { return nil }
            at += 2 + (Int(bytes[at]) | Int(bytes[at + 1]) << 8)
        }
        for flag: UInt8 in [8, 16] where flags & flag != 0 {
            while at < count, bytes[at] != 0 { at += 1 }
            at += 1
        }
        if flags & 2 != 0 { at += 2 }
        // At least one byte of data, then the 8-byte trailer.
        guard at < count - 8 else { return nil }
        func trailer(_ at: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) }
        }
        let size = Int(trailer(count - 4))
        guard size > 0, size <= maxSize else { return nil }
        var out = [UInt8](repeating: 0, count: size)
        let got = bytes.withUnsafeBufferPointer { source in
            compression_decode_buffer(&out, size, source.baseAddress! + at, count - 8 - at, nil, COMPRESSION_ZLIB)
        }
        guard got == size, crc32(out) == trailer(count - 8) else { return nil }
        return out
    }

    static func deflate(_ bytes: [UInt8]) -> Data? {
        guard !bytes.isEmpty, bytes.count <= maxSize else { return nil }
        var out = [UInt8](repeating: 0, count: bytes.count + 1024)
        let written = compression_encode_buffer(&out, out.count, bytes, bytes.count, nil, COMPRESSION_ZLIB)
        guard written > 0 else { return nil }
        var result = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3])
        result.append(contentsOf: out[0..<written])
        for value in [crc32(bytes), UInt32(bytes.count)] {
            for shift in 0..<4 { result.append(UInt8((value >> (8 * UInt32(shift))) & 0xFF)) }
        }
        return result
    }

    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 != 0 ? 0xEDB88320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var value: UInt32 = 0xFFFFFFFF
        for byte in bytes { value = table[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8) }
        return value ^ 0xFFFFFFFF
    }
}
