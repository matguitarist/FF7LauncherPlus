import Foundation

/// A tiny HTTP server on 127.0.0.1 for tests and the self-test: nothing leaves the Mac. It sends what the handler says, with ranges,
/// redirects, a dropped connection, or a page instead of a file.
public final class LocalWebServer: @unchecked Sendable {
    public struct Request: Sendable {
        public var method: String
        public var path: String
        /// Header names in lower case.
        public var headers: [String: String]
    }

    public enum Reply: Sendable {
        case plain(status: Int, headers: [String: String] = [:], body: Data = Data())
        /// A file: 200, or 206 for a Range request when `ranges` is true. The ETag also answers If-None-Match with 304.
        case file(Data, etag: String? = nil, ranges: Bool = true, headers: [String: String] = [:])
        /// Says it will send `file.count` bytes, sends only `sent`, and closes: a dropped connection. Honors Range.
        case dropped(Data, sent: Int, headers: [String: String] = [:])
        case redirect(String, status: Int = 302)
    }

    private let handler: @Sendable (Request) -> Reply
    private var descriptor: Int32 = -1
    public private(set) var port: UInt16 = 0
    private let lock = NSLock()
    private var log: [Request] = []
    private var stopped = false

    public init(handler: @escaping @Sendable (Request) -> Reply) throws {
        self.handler = handler
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw URLError(.cannotConnectToHost) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(fd, 16) == 0 else { close(fd); throw URLError(.cannotConnectToHost) }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } }
        port = UInt16(bigEndian: address.sin_port)
        descriptor = fd
        Thread.detachNewThread { [self] in acceptLoop(fd) }
    }

    public func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    /// Every request so far.
    public var requests: [Request] { lock.withLock { log } }

    public func stop() {
        lock.withLock { stopped = true }
        if descriptor >= 0 { shutdown(descriptor, SHUT_RDWR); close(descriptor); descriptor = -1 }
    }

    deinit { stop() }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { return }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { [self] in serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.range(of: Data("\r\n\r\n".utf8)) == nil, buffer.count < 65536 {
            let n = read(client, &chunk, chunk.count)
            if n <= 0 { return }
            buffer.append(contentsOf: chunk[0..<n])
        }
        let text = String(decoding: buffer, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        guard first.count >= 2 else { return }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let request = Request(method: String(first[0]), path: String(first[1]), headers: headers)
        lock.withLock { log.append(request) }
        send(handler(request), to: request, client: client)
    }

    private static let reasons = [200: "OK", 206: "Partial Content", 301: "Moved Permanently", 302: "Found", 304: "Not Modified", 307: "Temporary Redirect",
                                  403: "Forbidden", 404: "Not Found", 416: "Range Not Satisfiable", 429: "Too Many Requests", 500: "Internal Server Error"]

    private func write(_ client: Int32, status: Int, headers: [String: String], body: Data, declared: Int? = nil) {
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\nConnection: close\r\n"
        var all = headers
        all["Content-Length"] = String(declared ?? body.count)
        for (name, value) in all { head += "\(name): \(value)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        out.withUnsafeBytes { raw in
            var done = 0
            while done < raw.count {
                let n = Foundation.write(client, raw.baseAddress! + done, raw.count - done)
                if n <= 0 { return }
                done += n
            }
        }
    }

    /// The bytes a Range header asks for: (first, last), or nil when it isn't a plain range.
    static func range(_ header: String?, size: Int) -> (Int, Int)? {
        guard let header, header.hasPrefix("bytes="), let dash = header.firstIndex(of: "-") else { return nil }
        let a = String(header[header.index(header.startIndex, offsetBy: 6)..<dash]), b = String(header[header.index(after: dash)...])
        if a.isEmpty, let n = Int(b) { return (max(0, size - n), size - 1) }
        guard let start = Int(a) else { return nil }
        return (start, min(size - 1, Int(b) ?? size - 1))
    }

    private func send(_ reply: Reply, to request: Request, client: Int32) {
        switch reply {
        case .plain(let status, let headers, let body):
            write(client, status: status, headers: headers, body: request.method == "HEAD" ? Data() : body, declared: body.count)
        case .redirect(let location, let status):
            write(client, status: status, headers: ["Location": location], body: Data())
        case .file(let data, let etag, let ranges, let extra):
            var headers = extra
            if let etag { headers["ETag"] = etag }
            if ranges { headers["Accept-Ranges"] = "bytes" }
            if let etag, request.headers["if-none-match"] == etag { write(client, status: 304, headers: headers, body: Data(), declared: 0); return }
            if ranges, let (first, last) = Self.range(request.headers["range"], size: data.count),
               request.headers["if-range"] == nil || request.headers["if-range"] == etag {
                guard first <= last, first < data.count else { write(client, status: 416, headers: ["Content-Range": "bytes */\(data.count)"], body: Data()); return }
                headers["Content-Range"] = "bytes \(first)-\(last)/\(data.count)"
                write(client, status: 206, headers: headers, body: data.subdata(in: first..<(last + 1)))
            } else {
                write(client, status: 200, headers: headers, body: request.method == "HEAD" ? Data() : data, declared: data.count)
            }
        case .dropped(let data, let sent, let extra):
            var headers = extra
            headers["Accept-Ranges"] = "bytes"
            var body = data, status = 200
            if let (first, last) = Self.range(request.headers["range"], size: data.count), first <= last, first < data.count {
                headers["Content-Range"] = "bytes \(first)-\(last)/\(data.count)"
                body = data.subdata(in: first..<(last + 1)); status = 206
            }
            write(client, status: status, headers: headers, body: body.prefix(sent), declared: body.count)
        }
    }
}
