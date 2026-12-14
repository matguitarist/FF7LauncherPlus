import Foundation

/// A download link of the catalog, read: what it points at and whether the app may fetch it or must hand it to the browser.
/// Only http and https addresses are ever opened or fetched.
public enum ModLink: Equatable, Sendable {
    /// A file at an http or https address (`iros://Url/https$host/path`).
    case direct(URL)
    /// A Google Drive file, by its ID (`iros://GDrive/<id>`).
    case drive(String)
    /// A page for the browser: Mega, ExternalUrl, a plain web address.
    case browser(URL)
    /// Anything else (another scheme, nothing readable): never opened.
    case unusable

    public var isDownloadable: Bool {
        switch self {
        case .direct, .drive: true
        case .browser, .unusable: false
        }
    }

    private static let allowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.formUnion(.urlQueryAllowed)
        set.formUnion(.urlFragmentAllowed)
        set.insert(charactersIn: "%")
        return set
    }()

    /// "https$host/a b" or "https://host/a b" as a URL; spaces and brackets are escaped, an escape already there is kept.
    static func web(_ text: String) -> URL? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.contains("://"), let dollar = rest.firstIndex(of: "$") { rest.replaceSubrange(dollar...dollar, with: "://") }
        guard let escaped = rest.addingPercentEncoding(withAllowedCharacters: allowed), let url = URL(string: escaped),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    public static func parse(_ text: String) -> ModLink {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = link.lowercased()
        func after(_ prefix: String) -> String { String(link.dropFirst(prefix.count)) }
        if lower.hasPrefix("iros://url/") { return web(after("iros://url/")).map(ModLink.direct) ?? .unusable }
        if lower.hasPrefix("iros://gdrive/") {
            let id = after("iros://gdrive/").trimmingCharacters(in: .whitespacesAndNewlines)
            let valid = !id.isEmpty && id.count <= 128 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            return valid ? .drive(id) : .unusable
        }
        if lower.hasPrefix("iros://mega/") { return web(after("iros://mega/")).map(ModLink.browser) ?? .unusable }
        if lower.hasPrefix("iros://externalurl/") { return web(after("iros://externalurl/")).map(ModLink.browser) ?? .unusable }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return web(link).map(ModLink.browser) ?? .unusable }
        return .unusable
    }

    /// What to do with a mod's links: the files to try in order (https before http, otherwise the catalog's order), and a page for the browser.
    public struct Plan: Equatable, Sendable {
        public var downloads: [ModLink]
        public var browser: URL?
    }

    public static func plan(_ links: [String]) -> Plan {
        let parsed = links.map(parse)
        func secure(_ link: ModLink) -> Bool {
            if case .direct(let url) = link { return url.scheme?.lowercased() == "https" }
            return true
        }
        let files = parsed.filter(\.isDownloadable)
        let ordered = files.filter(secure) + files.filter { !secure($0) }
        var page: URL?
        for case .browser(let url) in parsed { page = page ?? url }
        return Plan(downloads: ordered, browser: page)
    }

    /// The address Google Drive sends a file from.
    public static func driveURL(_ id: String, base: String = "https://drive.usercontent.google.com/download") -> URL? {
        var parts = URLComponents(string: base)
        parts?.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "export", value: "download"), URLQueryItem(name: "confirm", value: "t")]
        return parts?.url
    }

    // MARK: Pages that aren't the file

    /// Whether the start of a "file" is a web page.
    public static func looksLikeHTML(_ head: Data) -> Bool {
        let text = String(decoding: head.prefix(2048), as: UTF8.self).lowercased()
        let trimmed = text.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
        return trimmed.hasPrefix("<!doctype html") || trimmed.hasPrefix("<html") || trimmed.hasPrefix("<head") || trimmed.hasPrefix("<?xml") && text.contains("<html")
            || (trimmed.hasPrefix("<") && text.contains("<html"))
    }

    /// Drive's large-file page: a form (id, export, confirm, uuid…) that sends the file. The address it builds, when it stays on the same
    /// host as `page` or on Google's own; nil when there is no such form.
    public static func driveConfirm(html: String, page: URL) -> URL? {
        guard let formRange = html.range(of: "<form[^>]*>", options: [.regularExpression, .caseInsensitive]) else { return nil }
        let form = String(html[formRange])
        guard let action = attribute("action", in: form), let base = URL(string: decodeEntities(action), relativeTo: page)?.absoluteURL else { return nil }
        var items: [URLQueryItem] = []
        let rest = html[formRange.upperBound...]
        var search = rest.startIndex
        while let input = rest.range(of: "<input[^>]*>", options: [.regularExpression, .caseInsensitive], range: search..<rest.endIndex) {
            let tag = String(rest[input])
            search = input.upperBound
            if let name = attribute("name", in: tag), let value = attribute("value", in: tag) {
                items.append(URLQueryItem(name: decodeEntities(name), value: decodeEntities(value)))
            }
        }
        guard !items.isEmpty, var parts = URLComponents(url: base, resolvingAgainstBaseURL: true) else { return nil }
        parts.queryItems = (parts.queryItems ?? []) + items
        guard let url = parts.url, ModNetwork_isWeb(url), let host = url.host?.lowercased(), let pageHost = page.host?.lowercased(),
              host == pageHost || host.hasSuffix(".google.com") || host.hasSuffix(".googleusercontent.com") else { return nil }
        return url
    }

    private static func ModNetwork_isWeb(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }

    /// Drive refusing a popular file for a while.
    public static func driveQuota(html: String) -> Bool {
        let text = html.lowercased()
        return text.contains("quota exceeded") || text.contains("too many users have viewed or downloaded") || text.contains("download quota")
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let match = tag.range(of: "\\b\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*')", options: [.regularExpression, .caseInsensitive]) else { return nil }
        let text = String(tag[match])
        guard let quote = text.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
        return String(text[text.index(after: quote)..<text.index(before: text.endIndex)])
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
    }
}
