import Foundation

/// FF7's LZS (Okumura LZSS: a 4096-byte ring, matches of 3 to 18 bytes), the stream 7th Heaven calls CompressLZS.
/// Reads only what it is given, never writes past `limit`, and never loops: every step consumes input.
public enum LZS {
    /// Why a stream couldn't be decoded.
    public enum Failure: Error, Equatable, Sendable {
        /// The output would pass the limit.
        case tooLarge
    }

    /// The bytes of an LZS stream. A stream cut short gives what was decoded so far, as the engine does.
    /// A 4-byte length in front of the stream (its own size, as FF7's LZS files have) is skipped when it matches.
    public static func decode(_ input: [UInt8], limit: Int) throws(Failure) -> [UInt8] {
        var start = 0
        if input.count >= 4 {
            let prefix = Int(input[0]) | Int(input[1]) << 8 | Int(input[2]) << 16 | Int(input[3]) << 24
            if prefix == input.count - 4 { start = 4 }
        }
        var out: [UInt8] = []
        out.reserveCapacity(min(limit, max(input.count * 3, 64)))
        var ring = [UInt8](repeating: 0, count: 4096)
        var r = 4078
        var i = start
        let n = input.count
        while i < n {
            let flags = input[i]
            i += 1
            for bit in 0..<8 {
                if i >= n { break }
                if (flags >> UInt8(bit)) & 1 == 1 {
                    let c = input[i]
                    i += 1
                    if out.count >= limit { throw .tooLarge }
                    out.append(c)
                    ring[r] = c
                    r = (r + 1) & 4095
                } else {
                    if i + 1 >= n { i = n; break }
                    let a = Int(input[i]), b = Int(input[i + 1])
                    i += 2
                    let position = a | ((b & 0xF0) << 4)
                    let length = (b & 0x0F) + 3
                    if out.count + length > limit { throw .tooLarge }
                    for k in 0..<length {
                        let c = ring[(position + k) & 4095]
                        out.append(c)
                        ring[r] = c
                        r = (r + 1) & 4095
                    }
                }
            }
        }
        return out
    }
}
