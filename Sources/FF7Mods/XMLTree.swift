import Foundation

/// A small element tree of a mod.xml, built with XMLParser. Mods in the wild have a byte order mark, an encoding the
/// declaration doesn't say, a bare "&", a wrong case or stray text between elements: the text is repaired first and the
/// tree keeps whatever was read before an error. No entity is ever resolved and no file or address is ever fetched.
final class XMLNode {
    let name: String
    var attributes: [String: String] = [:]   // keys lower case
    var text = ""
    var children: [XMLNode] = []

    init(name: String) { self.name = name }

    /// The first child with this name, in any case.
    func child(_ name: String) -> XMLNode? {
        children.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func all(_ name: String) -> [XMLNode] {
        children.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The trimmed text of the first child with this name.
    func value(_ name: String) -> String {
        child(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func attribute(_ name: String) -> String? { attributes[name.lowercased()] }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum XMLTree {
    /// The most bytes of a mod.xml we read, and the most elements and depth we keep.
    static let byteLimit = 8 << 20
    static let nodeLimit = 200_000
    static let depthLimit = 64

    struct Result {
        var root: XMLNode?
        /// The XML was damaged: the tree is what came before the error.
        var hadError: Bool
    }

    /// The text of the file: its byte order mark or declared encoding, else UTF-8, else Windows-1252.
    static func text(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(byteLimit))
        func utf16(_ body: ArraySlice<UInt8>, bigEndian: Bool) -> String {
            var units: [UInt16] = []
            var i = body.startIndex
            while i + 1 < body.endIndex {
                units.append(bigEndian ? UInt16(body[i]) << 8 | UInt16(body[i + 1]) : UInt16(body[i + 1]) << 8 | UInt16(body[i]))
                i += 2
            }
            return String(decoding: units, as: UTF16.self)
        }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: bytes.dropFirst(3), as: UTF8.self) }
        if bytes.starts(with: [0xFF, 0xFE]) { return utf16(bytes.dropFirst(2), bigEndian: false) }
        if bytes.starts(with: [0xFE, 0xFF]) { return utf16(bytes.dropFirst(2), bigEndian: true) }
        if bytes.count >= 4, bytes[0] == 0x3C, bytes[1] == 0, bytes[2] != 0 || bytes[3] == 0 { return utf16(bytes[...], bigEndian: false) }
        if bytes.count >= 4, bytes[0] == 0, bytes[1] == 0x3C { return utf16(bytes[...], bigEndian: true) }
        if !bytes.contains(0), let strict = String(validating: bytes, as: UTF8.self) { return strict }
        if let text = String(data: Data(bytes), encoding: .windowsCP1252) { return text }
        return String(data: Data(bytes), encoding: .isoLatin1) ?? ""
    }

    /// The text made safe for XMLParser: no declaration or doctype, no control characters, a bare "&" escaped.
    /// `nil` when it declares entities (nothing legitimate in a mod does).
    static func cleaned(_ text: String) -> String? {
        if text.range(of: "<!ENTITY", options: .caseInsensitive) != nil { return nil }
        var s = text
        if let range = s.range(of: "<\\?xml[^>]*\\?>", options: [.regularExpression, .caseInsensitive]), range.lowerBound == s.startIndex || s[..<range.lowerBound].allSatisfy(\.isWhitespace) {
            s.removeSubrange(range)
        }
        s = s.replacingOccurrences(of: "<!DOCTYPE[^>\\[]*>", with: "", options: [.regularExpression, .caseInsensitive])
        if s.range(of: "<!DOCTYPE", options: .caseInsensitive) != nil { return nil }
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v < 0x20 && v != 9 && v != 10 && v != 13 { continue }
            if v == 0xFFFE || v == 0xFFFF || (0xFDD0...0xFDEF).contains(v) { continue }
            out.append(scalar)
        }
        return String(out).replacingOccurrences(of: "&(?!(?:#[0-9]+|#x[0-9a-fA-F]+|[A-Za-z][A-Za-z0-9]*);)", with: "&amp;", options: .regularExpression)
    }

    static func parse(_ data: Data) -> Result {
        guard let cleaned = cleaned(text(data)) else { return Result(root: nil, hadError: true) }
        let builder = Builder()
        let parser = XMLParser(data: Data(cleaned.utf8))
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = builder
        let ok = parser.parse()
        return Result(root: builder.root, hadError: !ok)
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLNode?
        var stack: [XMLNode] = []
        var count = 0

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String]) {
            count += 1
            if count > XMLTree.nodeLimit || stack.count >= XMLTree.depthLimit { parser.abortParsing(); return }
            let node = XMLNode(name: elementName)
            for (key, value) in attributeDict { node.attributes[key.lowercased()] = value }
            if let parent = stack.last { parent.children.append(node) } else if root == nil { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            // Text of an element that has children is stray text between them: only leaves matter, but keep it cheap.
            if let node = stack.last, node.text.count < 1 << 20 { node.text += string }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let node = stack.last, node.text.count < 1 << 20 { node.text += String(decoding: CDATABlock, as: UTF8.self) }
        }
    }
}
