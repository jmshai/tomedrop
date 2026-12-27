import Foundation

/// A small HTTP server. E-readers use /k/<key>/…; everything else answers only to this Mac.
final class Server {
    private let lib: Library, page: URL, fd: Int32
    let port: UInt16
    private let slots = DispatchSemaphore(value: 48)
    private static let maxUpload = 500 << 20

    init(_ lib: Library, page: URL, ports: ClosedRange<UInt16>) throws {
        for p in ports {
            let s = socket(AF_INET, SOCK_STREAM, 0)
            var on: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, 4)
            var a = Self.address(INADDR_ANY, p)
            let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, 16) } }
            if ok == 0 && listen(s, 64) == 0 {
                (self.lib, self.page, fd, port) = (lib, page, s, p)
                return
            }
            close(s)
        }
        throw BadBook("No network port is free for TomeDrop to use.")
    }

    private static func address(_ ip: in_addr_t, _ port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = 16; a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = ip.bigEndian
        return a
    }

    func start() {
        Thread.detachNewThread { [self] in
            while true {
                slots.wait()
                var a = sockaddr_in(), n = socklen_t(16)
                let c = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(fd, $0, &n) } }
                if c < 0 { slots.signal(); usleep(50_000); continue }
                let local = a.sin_addr.s_addr == INADDR_LOOPBACK.bigEndian
                Thread.detachNewThread { [self] in
                    autoreleasepool { Connection(c, local: local, server: self).run() }
                    close(c)
                    slots.signal()
                }
            }
        }
    }

    /// This Mac's address on the local network. Connecting a UDP socket sends nothing.
    private static func lanAddress() -> String {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(s) }
        var a = address(0xC000_0201, 9), n = socklen_t(16)
        return withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, 16) == 0 && getsockname(s, $0, &n) == 0 }
                ? String(cString: inet_ntoa(p.pointee.sin_addr)) : "127.0.0.1"
        }
    }

    private final class Connection {
        let fd: Int32, local: Bool, s: Server, lib: Library
        var method = "", target = "", headers: [String: String] = [:], rest = Data()

        init(_ fd: Int32, local: Bool, server: Server) {
            (self.fd, self.local, s, lib) = (fd, local, server, server.lib)
            var on: Int32 = 1, t = timeval(tv_sec: 60, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        }

        func receive(_ max: Int) -> Data? {
            var b = Data(count: max)
            let n = b.withUnsafeMutableBytes { recv(fd, $0.baseAddress, max, 0) }
            return n > 0 ? b.prefix(n) : nil
        }
        @discardableResult func send(_ d: Data) -> Bool {
            d.withUnsafeBytes { p in
                var at = 0
                while at < p.count {
                    let n = Darwin.send(fd, p.baseAddress! + at, p.count - at, 0)
                    if n <= 0 { return false }
                    at += n
                }
                return true
            }
        }

        func run() {
            var head = Data()
            let blank = Data("\r\n\r\n".utf8)
            while head.range(of: blank) == nil {
                guard head.count < 32768, let more = receive(8192) else { return }
                head += more
            }
            let cut = head.range(of: blank)!
            rest = Data(head[cut.upperBound...])
            let lines = String(decoding: head[..<cut.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines[0].split(separator: " ")
            guard first.count == 3 else { return }
            (method, target) = (String(first[0]), String(first[1]))
            for l in lines.dropFirst() {
                guard let c = l.firstIndex(of: ":") else { continue }
                headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
            }
            let path = String(target.prefix { $0 != "?" })
            switch method {
            case "GET", "HEAD":
                do { try get(path) } catch { json(["error": error.localizedDescription], 409) }
            case "POST": post(path); linger()
            default: missing()
            }
        }

        /// Closing with unread data would reset the connection and could lose our reply, so read what is left first.
        func linger() {
            shutdown(fd, SHUT_WR)
            var t = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
            let stop = Date() + 10
            while Date() < stop, receive(1 << 18) != nil {}
        }

        func head(_ code: Int, _ type: String, _ size: Int, _ extra: [String] = []) {
            let names = [200: "OK", 400: "Bad Request", 404: "Not Found", 409: "Conflict"]
            send(Data((["HTTP/1.1 \(code) \(names[code] ?? "OK")", "Content-Type: \(type)", "Content-Length: \(size)", "Connection: close",
                        "X-Content-Type-Options: nosniff", "Referrer-Policy: no-referrer"] + extra + ["", ""]).joined(separator: "\r\n").utf8))
        }
        func reply(_ body: Data, _ type: String, _ code: Int = 200, cache: Bool = false) {
            head(code, type, body.count, ["Cache-Control: \(cache ? "private, max-age=604800" : "no-store")"])
            if method != "HEAD" { send(body) }
        }
        func json(_ o: [String: Any], _ code: Int = 200) {
            reply((try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8), "application/json", code)
        }
        func missing() { json(["error": "not found"], 404) }

        /// Settings answer only to this Mac, and only by a localhost address, so other websites cannot reach them.
        var isOwner: Bool {
            let host = (headers["host"] ?? "").split(separator: ":").first ?? ""
            return local && (host == "localhost" || host == "127.0.0.1")
        }

        func get(_ path: String) throws {
            let parts = path.split(separator: "/").map(String.init)
            if parts.count >= 2 && parts[0] == "k" {
                let a = Array(parts[1].utf8), b = Array(lib.token.utf8)
                guard a.count == b.count, zip(a, b).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else { return missing() }
                if !local { lib.deviceConnected() }
                return try device(Array(parts.dropFirst(2)), "/k/\(parts[1])")
            }
            guard isOwner else { return missing() }
            if path == "/" { return reply(try Data(contentsOf: s.page), "text/html; charset=utf-8") }
            guard path == "/api/state" else { return missing() }
            let base = "/k/\(lib.token)"
            json(lib.state(address: "http://\(Server.lanAddress()):\(s.port)\(base)", base: base))
        }

        func device(_ parts: [String], _ base: String) throws {
            if parts.isEmpty { return reply(Data(Feed.page(lib.shared(), base).utf8), "text/html; charset=utf-8") }
            if parts == ["opds"] { return reply(Data(Feed.opds(lib.shared(), base).utf8), Feed.type + ";charset=utf-8") }
            guard parts.count == 2, let b = lib.book(String(parts[1].prefix { $0 != "." })) else { return missing() }
            if parts[0] == "book" { return try sendBook(b) }
            guard parts[0] == "cover", let c = b.info.cover, let d = try Source(b.path).read(c) else { return missing() }
            reply(d, imageTypes[ext(c)]!, cache: target.contains("v="))
        }

        func sendBook(_ b: Book) throws {
            let url = try lib.file(for: b), f = try FileHandle(forReadingFrom: url)
            defer { try? f.close() }
            let size = Int(try f.seekToEnd())
            try f.seek(toOffset: 0)
            let bad = CharacterSet(charactersIn: "/\\:\"").union(.controlCharacters)
            let name = String(b.info.title.components(separatedBy: bad).joined(separator: " ").prefix(100)) + "." + b.ext
            let safe = name.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn:
                "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))!
            head(200, bookTypes[b.ext]!, size, ["Content-Disposition: attachment; filename=\"book.\(b.ext)\"; filename*=UTF-8''\(safe)"])
            if method == "HEAD" { return }
            if b.ext == "epub" { lib.progress.served(b.id, url) }
            while let d = try f.read(upToCount: 1 << 18), !d.isEmpty { if !send(d) { return } }
        }

        func body(_ size: Int, _ use: (Data) throws -> Void) throws {
            if headers["expect"]?.lowercased() == "100-continue" { send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) }
            var left = size
            while left > 0 {
                let d = rest.isEmpty ? receive(min(left, 1 << 18)) : rest.prefix(left)
                rest = Data()
                guard let d else { throw BadBook("Upload was interrupted") }
                try use(d)
                left -= d.count
            }
        }

        func post(_ path: String) {
            // The custom header stops other websites from posting here through the browser.
            guard isOwner, headers["x-tomedrop"] == "1" else { return missing() }
            do {
                let size = Int(headers["content-length"] ?? "") ?? 0
                var text = ""
                if path == "/api/upload" || path == "/api/cover" {
                    guard size > 0, size <= Server.maxUpload else { throw BadBook("File is empty or over 500 MB") }
                    let name = ((headers["x-name"] ?? "").removingPercentEncoding ?? "") as NSString
                    let tmp = lib.home.appendingPathComponent("upload-\(UUID().uuidString).\(bookTypes[ext(name as String)] == nil ? "tmp" : ext(name as String))")
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    FileManager.default.createFile(atPath: tmp.path, contents: nil)
                    let f = try FileHandle(forWritingTo: tmp)
                    defer { try? f.close() }
                    try body(size) { try f.write(contentsOf: $0) }
                    if path == "/api/cover" { text = try lib.setCover(headers["x-id"] ?? "", image: tmp) }
                    else { try lib.ingest(tmp, name: name.lastPathComponent) }
                } else {
                    guard size <= 1 << 20 else { throw BadBook("Request is too large") }
                    var d = Data()
                    try body(size) { d += $0 }
                    let o = try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
                    let ids = o["ids"] as? [String] ?? []
                    switch path {
                    case "/api/options": try lib.setOptions(o)
                    case "/api/sync": text = try lib.sync(ids)
                    case "/api/unhide": lib.unhide(o["id"] as? String ?? "")
                    case "/api/progress":
                        text = o["on"] as? Bool == false ? try lib.progress.turnOff()
                            : try lib.progress.signIn(server: o["server"] as? String ?? "", user: o["user"] as? String ?? "",
                                                      password: o["password"] as? String ?? "", create: o["create"] as? Bool == true)
                    case "/api/resume": text = try lib.progress.resume(o["id"] as? String ?? "")
                    case "/api/remove":
                        guard let p = Library.Place(rawValue: o["where"] as? String ?? "") else { throw BadBook("Unknown choice") }
                        text = try lib.remove(ids, from: p)
                    default: return missing()
                    }
                }
                json(["ok": true, "message": text])
            } catch { json(["error": error.localizedDescription], 400) }
        }
    }
}

/// What e-readers see: an OPDS catalog for reading apps, and a plain page for browsers.
enum Feed {
    static let type = "application/atom+xml;profile=opds-catalog;kind=acquisition"

    static func esc(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { ($0.value >= 32 || $0 == "\t" || $0 == "\n") && $0.value != 0xFFFE && $0.value != 0xFFFF }))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func opds(_ books: [Book], _ base: String) -> String {
        let iso = ISO8601DateFormatter()
        let when = { (t: Double) in iso.string(from: Date(timeIntervalSince1970: t)) }
        var out = """
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:opds="http://opds-spec.org/2010/catalog">
        <id>urn:tomedrop:library</id><title>TomeDrop</title><updated>\(when(books.map(\.added).max() ?? 0))</updated>
        <author><name>TomeDrop</name></author>
        <link rel="self" href="\(base)/opds" type="\(type)"/><link rel="start" href="\(base)/opds" type="\(type)"/>

        """
        for b in books {
            out += "<entry><id>urn:tomedrop:\(b.id)</id><title>\(esc(b.info.title))</title><updated>\(when(b.added))</updated>"
                + "<author><name>\(esc(b.info.author.nonEmpty ?? "Unknown"))</name></author>"
            if let c = b.info.cover {
                for rel in ["image", "image/thumbnail"] {
                    out += "<link rel=\"http://opds-spec.org/\(rel)\" href=\"\(base)/cover/\(b.id)\" type=\"\(imageTypes[ext(c)]!)\"/>"
                }
            }
            out += "<link rel=\"http://opds-spec.org/acquisition\" href=\"\(base)/book/\(b.id).\(b.ext)\" type=\"\(bookTypes[b.ext]!)\"/></entry>\n"
        }
        return out + "</feed>"
    }

    static func page(_ books: [Book], _ base: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>TomeDrop</title>
        <style>body{font:20px/1.4 serif;margin:20px;color:#000;background:#fff}ul{padding:0;list-style:none}
        li{padding:14px 0;border-bottom:1px solid #000}a{color:#000}</style>
        <h1>TomeDrop</h1><p>\(books.count) \(books.count == 1 ? "book" : "books"), newest first. Tap to download.</p><ul>
        """ + books.map { "<li><a href=\"\(base)/book/\($0.id).\($0.ext)\">\(esc($0.info.title))</a><br>\(esc($0.info.author))</li>" }.joined() + "</ul>"
    }
}
