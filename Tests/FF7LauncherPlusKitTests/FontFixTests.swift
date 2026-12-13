import Foundation
import Testing
@testable import FF7LauncherPlusKit

@Suite("FontFix")
struct FontFixTests {
    /// A window.bin with two small sections, then the gzip'd widths, then some bytes after.
    static func windowBin(widths: [UInt8], after: [UInt8] = [9, 9, 9]) -> Data {
        var data = Data()
        for body in [[UInt8]([1, 2, 3, 4]), [UInt8]([5, 6])] {
            data.append(contentsOf: [UInt8(body.count), 0, 0xAA, 0xBB, 0xCC, 0xDD])
            data.append(contentsOf: body)
        }
        let packed = Gzip.deflate(widths)!
        data.append(contentsOf: [UInt8(packed.count & 0xFF), UInt8(packed.count >> 8), 1, 2, 3, 4])
        data.append(packed)
        data.append(contentsOf: after)
        return data
    }

    static var widths: [UInt8] {
        var widths = [UInt8](repeating: 0x07, count: 256)
        widths[0x10] = 8                     // another letter with width 8: not ours to change
        widths[0x2D] = 0xA8                  // M: 8 with the top bits 101
        widths[0x37] = 0x28                  // W
        widths[0x4D] = 0x08                  // m
        widths[0x57] = 0xE8                  // w
        return widths
    }

    @Test("Widths 8 become 11 for M, W, m and w, with the top 3 bits kept; everything else stays")
    func changesOnlyTheFour() throws {
        let original = Self.windowBin(widths: Self.widths)
        let fixed = try #require(FontFix.fix(original))
        // The bytes before and after the widths are the same.
        #expect(fixed.prefix(24) == original.prefix(24))
        #expect(fixed.suffix(3) == Data([9, 9, 9]))
        // Read the widths back: the third section starts after two sections of 6 + 4 and 6 + 2 bytes.
        let size = Int(fixed[18]) | Int(fixed[19]) << 8
        #expect(Array(fixed[20..<24]) == [1, 2, 3, 4])
        let widths = try #require(Gzip.inflate(Data(fixed[24..<(24 + size)])))
        var expected = Self.widths
        expected[0x2D] = 0xAB
        expected[0x37] = 0x2B
        expected[0x4D] = 0x0B
        expected[0x57] = 0xEB
        #expect(widths == expected)
        #expect(widths[0x10] == 8)
        // Fixing again finds nothing to do.
        #expect(FontFix.fix(fixed) == nil)
    }

    @Test("A width that isn't 8 is left alone, and a file with nothing to fix gives nil")
    func nothingToFix() {
        var widths = Self.widths
        for code in FontFix.wideCodes { widths[code] = 9 }
        #expect(FontFix.fix(Self.windowBin(widths: widths)) == nil)
        widths = [UInt8](repeating: 0, count: 0x20)   // shorter than the codes
        #expect(FontFix.fix(Self.windowBin(widths: widths)) == nil)
    }

    @Test("A file cut at any length gives nil and never a crash")
    func truncated() {
        let original = Self.windowBin(widths: Self.widths, after: [])
        for length in 0..<original.count {
            // Cut the file at `length`: only a file whose gzip is whole can be read, and then it still has to be fixed.
            let result = FontFix.fix(original.prefix(length))
            if length < original.count { #expect(result == nil, "length \(length)") }
        }
        #expect(FontFix.fix(original) != nil)
    }

    @Test("Garbage gives nil and never a crash")
    func garbage() {
        var seed: UInt64 = 0x1234_5678
        func next() -> UInt8 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: seed >> 33)
        }
        for round in 0..<300 {
            let bytes = (0..<(round % 97 + 1)).map { _ in next() }
            #expect(FontFix.fix(Data(bytes)) == nil)
            #expect(Gzip.inflate(Data(bytes)) == nil)
        }
        // A real file with one byte changed anywhere: nil or a fixed file, never a crash.
        let original = Self.windowBin(widths: Self.widths)
        for index in 0..<original.count {
            var changed = original
            changed[index] ^= 0xFF
            _ = FontFix.fix(changed)
        }
        // Sizes that point past the end.
        var lying = Self.windowBin(widths: Self.widths)
        lying[0] = 0xFF
        lying[1] = 0xFF
        #expect(FontFix.fix(lying) == nil)
    }

    @Test("A gzip that lies about its size or whose checksum is wrong is refused")
    func gzipLies() throws {
        let packed = try #require(Gzip.deflate([1, 2, 3, 4, 5, 6, 7, 8]))
        #expect(Gzip.inflate(packed) == [1, 2, 3, 4, 5, 6, 7, 8])
        var huge = packed
        for index in (huge.count - 4)..<huge.count { huge[index] = 0xFF }
        #expect(Gzip.inflate(huge) == nil)
        var badCRC = packed
        badCRC[badCRC.count - 8] ^= 1
        #expect(Gzip.inflate(badCRC) == nil)
        var zero = packed
        for index in (zero.count - 4)..<zero.count { zero[index] = 0 }
        #expect(Gzip.inflate(zero) == nil)
        // Header flags that run off the end.
        var flagged = packed
        flagged[3] = 0x1F
        #expect(Gzip.inflate(flagged) == nil)
        #expect(Gzip.deflate([]) == nil)
    }
}

@Suite("FFNxConfig")
struct FFNxConfigTests {
    let template = """
    # settings
    #[FULLSCREEN]
    # fullscreen = true is a comment
    fullscreen = true # keep this
    aspect_ratio = 0
    path = "a # b"
      show_fps    =   true
    game_language = 0

    """

    @Test("Only the named keys change; comments, spacing and other lines stay")
    func keyLevel() {
        let result = FFNxConfig.set(template, [("fullscreen", "false"), ("show_fps", "false"), ("game_language", "2")])
        #expect(result == """
        # settings
        #[FULLSCREEN]
        # fullscreen = true is a comment
        fullscreen = false # keep this
        aspect_ratio = 0
        path = "a # b"
          show_fps = false
        game_language = 2

        """)
    }

    @Test("A key that is absent is added, before any table")
    func absent() {
        #expect(FFNxConfig.set("a = 1\n", [("b", "2")]) == "a = 1\nb = 2\n")
        #expect(FFNxConfig.set("a = 1", [("b", "2")]) == "a = 1\nb = 2")
        #expect(FFNxConfig.set("a = 1\n[t]\nc = 3\n", [("b", "2")]) == "a = 1\nb = 2\n[t]\nc = 3\n")
    }

    @Test("Windows line endings stay")
    func lineEndings() {
        #expect(FFNxConfig.set("a = 1\r\nb = 2\r\n", [("a", "5"), ("c", "7")]) == "a = 5\r\nb = 2\r\nc = 7\r\n")
    }

    @Test("A key's prefix or suffix is not the key")
    func exactKey() {
        #expect(FFNxConfig.set("show_fps_x = 1\nx_show_fps = 1\n", [("show_fps", "0")]) == "show_fps_x = 1\nx_show_fps = 1\nshow_fps = 0\n")
    }
}
