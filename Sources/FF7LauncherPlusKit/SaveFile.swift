import Foundation

/// One PC save file of FF7: `save00.ff7` to `save09.ff7`, each holding up to 15 saves (S-022).
/// A file is 65109 bytes: a 9-byte header starting 71 73 27 06, whose bytes 5 and 6 are a little-endian mask of the
/// slots in use (bit 0 is slot 1), then 15 slots of 0x10F4 bytes. A slot starts with its CRC-16 (polynomial 0x1021,
/// start 0xFFFF, not reflected, over the rest of the slot, then inverted). Parsing never reads outside the bytes and
/// never traps: anything that isn't a save file is `nil`.
public struct SaveFile: Equatable, Sendable {
    public static let fileSize = 65109
    public static let magic: [UInt8] = [0x71, 0x73, 0x27, 0x06]
    public static let headerSize = 9
    public static let slotSize = 0x10F4
    public static let slotCount = 15

    public enum SlotState: Equatable, Sendable {
        /// Nothing saved.
        case empty
        /// A save with the right checksum.
        case used
        /// Marked as used, but the checksum is wrong (or the slot is all zeros): the game says "data ruined".
        case damaged
    }

    public struct Slot: Equatable, Sendable {
        /// 0 to 14.
        public var index: Int
        public var state: SlotState
        /// Meaningful for a used slot.
        public var level: Int
        public var playSeconds: Int
        public var place: String
    }

    public var slots: [Slot]

    /// Saves with the right checksum.
    public var used: Int { slots.filter { $0.state == .used }.count }
    public var damaged: Int { slots.filter { $0.state == .damaged }.count }
    /// Every slot that holds something, damaged ones too.
    public var saves: Int { used + damaged }
    /// The used save with the longest play time (the first one when two are equal).
    public var latest: Slot? {
        slots.filter { $0.state == .used }.reduce(nil as Slot?) { best, slot in
            guard let best else { return slot }
            return slot.playSeconds > best.playSeconds ? slot : best
        }
    }
    /// Something in the file can be put in the game.
    public var isUsable: Bool { used > 0 }

    /// The right size and the header's magic: what makes a save file, whatever it is called.
    public static func looksLikeSave(_ data: Data) -> Bool {
        data.count == fileSize && data.prefix(magic.count).elementsEqual(magic)
    }

    /// Reads what the file holds; nil when it isn't a save file.
    public static func parse(_ data: Data) -> SaveFile? {
        guard looksLikeSave(data) else { return nil }
        let bytes = [UInt8](data)
        let mask = Int(bytes[5]) | Int(bytes[6]) << 8
        var slots: [Slot] = []
        for index in 0..<slotCount {
            let start = headerSize + index * slotSize
            let end = start + slotSize
            guard end <= bytes.count else { return nil }
            let slot = bytes[start..<end]
            let marked = mask & (1 << index) != 0
            let stored = Int(bytes[start]) | Int(bytes[start + 1]) << 8
            let right = checksum(bytes, from: start + 4, to: end) == stored
            let zeros = slot.allSatisfy { $0 == 0 }
            let state: SlotState = marked ? (right ? .used : .damaged) : (right && !zeros ? .used : .empty)
            var level = 0, seconds = 0, place = ""
            if state == .used {
                level = Int(bytes[start + 0x04])
                seconds = Int(bytes[start + 0x24]) | Int(bytes[start + 0x25]) << 8 | Int(bytes[start + 0x26]) << 16 | Int(bytes[start + 0x27]) << 24
                place = placeName(bytes[(start + 0x28)..<(start + 0x48)])
            }
            slots.append(Slot(index: index, state: state, level: level, playSeconds: seconds, place: place))
        }
        return SaveFile(slots: slots)
    }

    /// CRC-16, polynomial 0x1021, start 0xFFFF, not reflected, inverted at the end.
    static func checksum(_ bytes: [UInt8], from: Int, to: Int) -> Int {
        var crc: UInt16 = 0xFFFF
        for byte in bytes[from..<to] {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return Int(crc ^ 0xFFFF)
    }

    /// The place's name: 0xFF ends it, each other byte plus 0x20 is a Mac Roman character.
    static func placeName(_ field: ArraySlice<UInt8>) -> String {
        var text: [UInt8] = []
        for byte in field {
            if byte == 0xFF { break }
            text.append(byte &+ 0x20)
        }
        return (String(bytes: text, encoding: .macOSRoman) ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// Play time as the game shows it: hours and minutes ("21:14").
    public static func timeText(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 3600, seconds % 3600 / 60)
    }

    // MARK: Made-up files (tests, snapshots and the self-test)

    /// A save file built in code, with valid checksums. `slots` are the used ones, in order; `damaged` slot numbers (0 to 14)
    /// are marked used with a wrong checksum. Never a real save.
    public struct Made: Sendable {
        public var level: Int
        public var seconds: Int
        public var place: String
        public init(level: Int, seconds: Int, place: String) {
            self.level = level
            self.seconds = seconds
            self.place = place
        }
    }

    public static func made(_ saves: [Made], damaged: [Int] = [], markedUsed: Bool = true) -> Data {
        var bytes = [UInt8](repeating: 0, count: fileSize)
        bytes.replaceSubrange(0..<4, with: magic)
        var mask = 0
        for (index, save) in saves.prefix(slotCount).enumerated() {
            let start = headerSize + index * slotSize
            if markedUsed { mask |= 1 << index }
            bytes[start + 0x04] = UInt8(clamping: save.level)
            for shift in 0..<4 { bytes[start + 0x24 + shift] = UInt8(truncatingIfNeeded: save.seconds >> (8 * shift)) }
            var name = Array(save.place.unicodeScalars.prefix(31).compactMap { UInt8(exactly: $0.value) }.map { $0 &- 0x20 })
            name.append(0xFF)
            bytes.replaceSubrange((start + 0x28)..<(start + 0x28 + name.count), with: name)
            // Some filler, so two slots are never the same.
            for offset in stride(from: 0x80, to: 0x200, by: 7) { bytes[start + offset] = UInt8(truncatingIfNeeded: index * 31 + offset) }
            let crc = checksum(bytes, from: start + 4, to: start + slotSize)
            bytes[start] = UInt8(crc & 0xFF)
            bytes[start + 1] = UInt8(crc >> 8)
        }
        for index in damaged where (0..<slotCount).contains(index) {
            let start = headerSize + index * slotSize
            mask |= 1 << index
            bytes[start + 0x100] ^= 0x5A
            if index >= saves.count { bytes[start] = 0x12; bytes[start + 1] = 0x34 }
        }
        bytes[5] = UInt8(mask & 0xFF)
        bytes[6] = UInt8(mask >> 8)
        return Data(bytes)
    }
}
