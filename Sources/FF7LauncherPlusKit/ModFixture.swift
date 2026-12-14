import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Made-up mods for tests, snapshots and the self-test: small .iro files with a mod.xml and a drawn picture (nothing from the game).
public enum ModFixture {
    public struct Spec: Sendable {
        public var id: String?
        public var name: String
        public var version = "1.0"
        public var author = "Sample Author"
        public var category = "Textures"
        public var description = "A made-up mod for testing."
        /// XML placed inside <ModInfo> after the usual fields: options, folders, compatibility, order, FFNx.
        public var extra = ""
        public var color: (Double, Double, Double) = (0.2, 0.5, 0.4)
        public var files: [String] = ["data/field/sample.txt"]
        /// Extra pictures drawn into the mod (option previews), by file name.
        public var images: [String] = []

        public init(id: String? = nil, name: String) {
            self.id = id
            self.name = name
        }
    }

    public static func png(color: (Double, Double, Double), width: Int = 320, height: Int = 200) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
        let top = CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
        let bottom = CGColor(red: color.0 * 0.4, green: color.1 * 0.4, blue: color.2 * 0.6, alpha: 1)
        if let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.35))
        context.fillEllipse(in: CGRect(x: width / 2 - height / 4, y: height / 4, width: height / 2, height: height / 2))
        let out = NSMutableData()
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    public static func modXML(_ spec: Spec) -> String {
        """
        <?xml version="1.0"?>
        <ModInfo>
          \(spec.id.map { "<ID>\($0)</ID>" } ?? "")
          <Name>\(spec.name)</Name>
          <Author>\(spec.author)</Author>
          <Version>\(spec.version)</Version>
          <Category>\(spec.category)</Category>
          <Description>\(spec.description)</Description>
          <PreviewFile>preview.png</PreviewFile>
          \(spec.extra)
        </ModInfo>
        """
    }

    /// An .iro with stored files (version 0x10002).
    public static func iro(_ files: [(name: String, data: Data)]) -> Data {
        func le(_ value: UInt64, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) } }
        var body = Data()
        var directory = le(UInt64(files.count), 4)
        for file in files {
            let offset = UInt64(16 + body.count)
            body.append(file.data)
            let name = file.name.utf16.flatMap { le(UInt64($0), 2) }
            directory += le(UInt64(4 + name.count + 16), 2) + le(UInt64(name.count), 2) + name + le(0, 4) + le(offset, 8) + le(UInt64(file.data.count), 4)
        }
        return Data(Array("IROS".utf8) + le(0x10002, 4) + le(0, 4) + le(UInt64(16 + body.count), 4)) + body + Data(directory)
    }

    /// Writes the mod as `<folder>/<file name>.iro` and returns it.
    @discardableResult
    public static func write(_ spec: Spec, fileName: String? = nil, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var files: [(name: String, data: Data)] = [("mod.xml", Data(modXML(spec).utf8)), ("preview.png", png(color: spec.color))]
        for name in spec.files { files.append((name, Data(name.utf8))) }
        for (n, name) in spec.images.enumerated() { files.append((name, png(color: (0.3 + 0.2 * Double(n), 0.4, 0.7 - 0.2 * Double(n))))) }
        let url = folder.appending(path: (fileName ?? spec.name) + ".iro")
        try iro(files).write(to: url)
        return url
    }
}
