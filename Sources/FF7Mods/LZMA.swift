import Foundation

/// Raw LZMA1, the kind an .iro entry holds: no header, the properties and the size come from the entry.
/// Compression.framework can't read it, so this is our own decoder: every read is checked, the output never passes
/// the size the entry declares or `limit`, and a damaged stream throws instead of looping or crashing.
public enum LZMA {
    public enum Failure: Error, Equatable, Sendable {
        case badProperties
        case tooLarge
        case damaged
    }

    /// `properties` is the 5-byte LZMA header (the lc/lp/pb byte, then the dictionary size); `size` the decoded length.
    public static func decode(_ input: ArraySlice<UInt8>, properties: [UInt8], size: Int, limit: Int) throws(Failure) -> [UInt8] {
        guard properties.count >= 5 else { throw .badProperties }
        var d = Int(properties[0])
        guard d < 9 * 5 * 5 else { throw .badProperties }
        let lc = d % 9
        d /= 9
        let lp = d % 5
        let pb = d / 5
        guard size >= 0 else { throw .damaged }
        guard size <= limit else { throw .tooLarge }
        var decoder = Decoder(input: input, lc: lc, lp: lp, pb: pb)
        return try decoder.run(size: size)
    }

    private struct Decoder {
        let input: ArraySlice<UInt8>
        var position: Int
        var range: UInt32 = 0xFFFF_FFFF
        var code: UInt32 = 0
        let lc: Int, lp: Int, pb: Int
        var probs: [UInt16]
        // Offsets of each model inside `probs`.
        static let isMatch = 0
        static let isRep = isMatch + 12 << 4
        static let isRepG0 = isRep + 12
        static let isRepG1 = isRepG0 + 12
        static let isRepG2 = isRepG1 + 12
        static let isRep0Long = isRepG2 + 12
        static let posSlot = isRep0Long + 12 << 4          // 4 trees of 64
        static let posDecoders = posSlot + 4 * 64          // 115
        static let align = posDecoders + 115               // 16
        static let lenCoder = align + 16                   // 2 + 16*8 + 16*8 + 256 = 514
        static let repLenCoder = lenCoder + 514
        static let literal = repLenCoder + 514

        init(input: ArraySlice<UInt8>, lc: Int, lp: Int, pb: Int) {
            self.input = input
            self.position = input.startIndex
            self.lc = lc
            self.lp = lp
            self.pb = pb
            probs = [UInt16](repeating: 1024, count: Decoder.literal + 0x300 << (lc + lp))
        }

        @inline(__always) mutating func nextByte() throws(Failure) -> UInt32 {
            guard position < input.endIndex else { throw .damaged }
            defer { position += 1 }
            return UInt32(input[position])
        }

        mutating func start() throws(Failure) {
            guard try nextByte() == 0 else { throw .damaged }
            for _ in 0..<4 { code = code << 8 | (try nextByte()) }
            if code == range { throw .damaged }
        }

        @inline(__always) mutating func normalize() throws(Failure) {
            if range < 1 << 24 {
                range <<= 8
                code = code << 8 | (try nextByte())
            }
        }

        @inline(__always) mutating func bit(_ index: Int) throws(Failure) -> Int {
            let p = UInt32(probs[index])
            let bound = (range >> 11) &* p
            let result: Int
            if code < bound {
                range = bound
                probs[index] = UInt16(p &+ ((2048 &- p) >> 5))
                result = 0
            } else {
                range &-= bound
                code &-= bound
                probs[index] = UInt16(p &- (p >> 5))
                result = 1
            }
            try normalize()
            return result
        }

        mutating func direct(_ count: Int) throws(Failure) -> UInt32 {
            var result: UInt32 = 0
            for _ in 0..<count {
                range >>= 1
                code &-= range
                let t = 0 &- (code >> 31)
                code &+= range & t
                if code == range { throw .damaged }
                try normalize()
                result = result << 1 &+ t &+ 1
            }
            return result
        }

        mutating func tree(_ base: Int, _ bits: Int) throws(Failure) -> Int {
            var m = 1
            for _ in 0..<bits { m = m << 1 | (try bit(base + m)) }
            return m - (1 << bits)
        }

        mutating func reverseTree(_ base: Int, _ bits: Int) throws(Failure) -> Int {
            var m = 1
            var symbol = 0
            for i in 0..<bits {
                let b = try bit(base + m)
                m = m << 1 | b
                symbol |= b << i
            }
            return symbol
        }

        mutating func length(_ base: Int, _ posState: Int) throws(Failure) -> Int {
            if try bit(base) == 0 { return try tree(base + 2 + posState << 3, 3) }
            if try bit(base + 1) == 0 { return 8 + (try tree(base + 2 + 128 + posState << 3, 3)) }
            return 16 + (try tree(base + 2 + 256, 8))
        }

        mutating func run(size: Int) throws(Failure) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: size)
            if size == 0 { return out }
            try start()
            var state = 0
            var rep0 = 0, rep1 = 0, rep2 = 0, rep3 = 0
            var pos = 0
            let pbMask = (1 << pb) - 1
            let lpMask = (1 << lp) - 1
            while pos < size {
                let posState = pos & pbMask
                if try bit(Decoder.isMatch + state << 4 + posState) == 0 {
                    let previous = pos > 0 ? Int(out[pos - 1]) : 0
                    let base = Decoder.literal + 0x300 * (((pos & lpMask) << lc) + (previous >> (8 - lc)))
                    var symbol = 1
                    if state >= 7 {
                        guard rep0 < pos else { throw .damaged }
                        var matchByte = Int(out[pos - rep0 - 1])
                        while symbol < 0x100 {
                            let matchBit = (matchByte >> 7) & 1
                            matchByte <<= 1
                            let b = try bit(base + ((1 + matchBit) << 8) + symbol)
                            symbol = symbol << 1 | b
                            if matchBit != b { break }
                        }
                    }
                    while symbol < 0x100 { symbol = symbol << 1 | (try bit(base + symbol)) }
                    out[pos] = UInt8(truncatingIfNeeded: symbol)
                    pos += 1
                    state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6)
                    continue
                }
                var len: Int
                if try bit(Decoder.isRep + state) != 0 {
                    guard pos > 0 else { throw .damaged }
                    if try bit(Decoder.isRepG0 + state) == 0 {
                        if try bit(Decoder.isRep0Long + state << 4 + posState) == 0 {
                            guard rep0 < pos else { throw .damaged }
                            state = state < 7 ? 9 : 11
                            out[pos] = out[pos - rep0 - 1]
                            pos += 1
                            continue
                        }
                    } else {
                        let distance: Int
                        if try bit(Decoder.isRepG1 + state) == 0 {
                            distance = rep1
                        } else {
                            if try bit(Decoder.isRepG2 + state) == 0 {
                                distance = rep2
                            } else {
                                distance = rep3
                                rep3 = rep2
                            }
                            rep2 = rep1
                        }
                        rep1 = rep0
                        rep0 = distance
                    }
                    len = try length(Decoder.repLenCoder, posState)
                    state = state < 7 ? 8 : 11
                } else {
                    rep3 = rep2
                    rep2 = rep1
                    rep1 = rep0
                    len = try length(Decoder.lenCoder, posState)
                    state = state < 7 ? 7 : 10
                    let lenState = min(len, 3)
                    let slot = try tree(Decoder.posSlot + lenState << 6, 6)
                    if slot < 4 {
                        rep0 = slot
                    } else {
                        let directBits = (slot >> 1) - 1
                        var distance = (2 | (slot & 1)) << directBits
                        if slot < 14 {
                            distance += try reverseTree(Decoder.posDecoders + distance - slot, directBits)
                        } else {
                            distance += Int(try direct(directBits - 4)) << 4
                            distance += try reverseTree(Decoder.align, 4)
                        }
                        rep0 = distance
                    }
                    // 0xFFFFFFFF is the end marker: the stream ended before the declared size.
                    if rep0 >= 0xFFFF_FFFF { throw .damaged }
                }
                len += 2
                guard rep0 < pos else { throw .damaged }
                len = min(len, size - pos)
                let from = pos - rep0 - 1
                for k in 0..<len { out[pos + k] = out[from + k] }
                pos += len
            }
            return out
        }
    }
}
