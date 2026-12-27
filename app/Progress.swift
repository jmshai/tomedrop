import AppKit
import CryptoKit
import SQLite3

/// Shares reading positions with KOReader through a KOReader sync server. Apple's databases are only ever read.
final class Progress {
    struct Settings: Codable {
        var on = false, server = "", user = "", key = ""
        var copies: [String: [String]] = [:]  // KOReader's name for each file an e-reader downloaded, newest last
        var resumed: [String: Double]?         // the e-reader place each book was last continued from, by its time
    }
    struct Place { let asset, cfi: String, at: Double }
    struct Remote { let device, cfi: String, percent, at: Double, asset: String, folder: URL }
    /// Picking up a little early helps after a break. This is about half a page, or 25 seconds of reading.
    private static let early = 600

    private unowned let lib: Library
    private let file: URL
    private let lock = NSRecursiveLock(), running = NSLock()
    private var set = Settings()
    private var waiting: [String: Remote] = [:]   // newer places on other devices
    private var checked: [String: (cfi: String, at: Date)] = [:]
    private var problem = "", lastSync: Double?
    private static let device = "Apple Books", deviceID = "TOMEDROP"

    init(_ lib: Library) {
        self.lib = lib
        file = lib.home.appendingPathComponent("progress.json")
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Settings.self, from: d) { set = s }
    }
    @discardableResult private func locked<T>(_ f: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try f()
    }
    private func save() throws {
        try JSONEncoder().encode(set).write(to: file, options: .atomic)
        chmod(file.path, 0o600)
    }

    func start() {
        Thread.detachNewThread { [self] in
            while true {
                autoreleasepool { run() }
                Thread.sleep(forTimeInterval: 60)
            }
        }
    }

    func state() -> [String: Any] {
        locked { ["on": set.on, "server": set.server, "user": set.user, "error": problem, "last": lastSync as Any? ?? NSNull()] }
    }
    func waiting(_ id: String) -> [String: Any]? {
        locked { waiting[id].map { ["device": $0.device, "percent": $0.percent] } }
    }

    // MARK: Account

    /// The account is checked before anything is saved.
    func signIn(server: String, user: String, password: String, create: Bool) throws -> String {
        let user = user.trimmingCharacters(in: .whitespaces)
        let server = server.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n"))
        guard !user.isEmpty, !password.isEmpty else { throw BadBook("Enter a username and password") }
        try Self.allow(server)
        var new = locked { set }
        (new.server, new.user, new.key, new.on) = (server, user, Self.md5(Data(password.utf8)), true)
        if create {
            let r = try call(new, "POST", "/users/create", ["username": user, "password": new.key])
            guard r.code == 201 else { throw BadBook(r.body["message"] as? String ?? "The server did not create an account") }
        }
        guard try call(new, "GET", "/users/auth").code == 200 else { throw BadBook("The server did not accept that username and password") }
        try locked { set = new; problem = ""; checked = [:]; waiting = [:]; try save() }
        DispatchQueue.global().async { self.run() }
        return "Reading progress is on"
    }
    func turnOff() throws -> String {
        try locked { (set.on, set.key, problem) = (false, "", ""); waiting = [:]; checked = [:]; try save() }
        return "Reading progress is off"
    }

    /// The login would be readable on the way, so plain http is only for the local network.
    private static func allow(_ server: String) throws {
        guard let u = URL(string: server), let host = u.host, u.user == nil, u.query == nil, ["http", "https"].contains(u.scheme ?? "") else {
            throw BadBook("Enter the full server address, starting with https://")
        }
        let n = host.split(separator: ".").compactMap { Int($0) }
        let near = !host.contains(".") && !host.contains(":") || host.hasSuffix(".local")
            || n.count == 4 && (n[0] == 127 || n[0] == 10 || n[0] == 192 && n[1] == 168 || n[0] == 172 && (16...31).contains(n[1]))
        if u.scheme == "http" && !near { throw BadBook("Use an https:// address for a server on the internet") }
    }

    // MARK: Server

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {  // they would carry the login elsewhere
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest,
                        completionHandler done: @escaping (URLRequest?) -> Void) { done(nil) }
    }
    private let web: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 20
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()

    /// Servers may limit how fast requests come in, which a large library runs into, so wait and try again.
    private func call(_ s: Settings, _ method: String, _ path: String, _ body: [String: Any]? = nil) throws -> (code: Int, body: [String: Any]) {
        for wait in [1.0, 3, 6] {
            let r = try send(s, method, path, body)
            if r.code != 429 && r.code != 503 { return r }
            Thread.sleep(forTimeInterval: wait)
        }
        return try send(s, method, path, body)
    }
    private func send(_ s: Settings, _ method: String, _ path: String, _ body: [String: Any]?) throws -> (code: Int, body: [String: Any]) {
        guard let u = URL(string: s.server + path) else { throw BadBook("The server address is not valid") }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.setValue("application/vnd.koreader.v1+json", forHTTPHeaderField: "Accept")
        r.setValue(s.user, forHTTPHeaderField: "x-auth-user")
        r.setValue(s.key, forHTTPHeaderField: "x-auth-key")
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let done = DispatchSemaphore(value: 0)
        var out: (Int, [String: Any])?, failure: Error?
        web.dataTask(with: r) { d, resp, e in
            if let h = resp as? HTTPURLResponse {
                out = (h.statusCode, (try? JSONSerialization.jsonObject(with: d ?? Data())) as? [String: Any] ?? [:])
            }
            failure = e
            done.signal()
        }.resume()
        done.wait()
        guard let out else { throw BadBook("Could not reach the sync server. \(failure?.localizedDescription ?? "")") }
        return out
    }

    // MARK: Books

    static func md5(_ d: Data) -> String { Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// KOReader's name for a file: a hash of 1 KB samples at growing distances.
    static func koreaderName(_ url: URL) throws -> String {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        var sample = Data()
        for at in [0] + (0...10).map({ UInt64(1024) << (2 * $0) }) {
            try f.seek(toOffset: at)
            guard let d = try f.read(upToCount: 1024), !d.isEmpty else { break }
            sample += d
        }
        return md5(sample)
    }

    /// Remembers what an e-reader downloaded: a later cover change gives the file another name.
    func served(_ id: String, _ url: URL) {
        guard let name = try? Self.koreaderName(url) else { return }
        locked {
            var all = set.copies[id] ?? []
            if all.last == name { return }
            all.removeAll { $0 == name }
            set.copies[id] = Array((all + [name]).suffix(4))
            try? save()
        }
    }

    // MARK: Apple Books

    private static var appleData: URL {
        #if TESTING
        return URL(fileURLWithPath: ProcessInfo.processInfo.environment["TOMEDROP_APPLE_DB"] ?? "/nonexistent")
        #else
        return URL(fileURLWithPath: NSHomeDirectory() + "/Library/Containers/com.apple.iBooksX/Data/Documents")
        #endif
    }
    private static func rows(_ folder: String, _ sql: String) throws -> [[String]] {
        let dir = appleData.appendingPathComponent(folder)
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".sqlite") }.sorted() } catch {
            throw BadBook("TomeDrop cannot read your place in Apple Books. \(error.localizedDescription)")
        }
        guard let n = names.last else { throw BadBook("Apple Books has no reading positions on this Mac yet") }
        var db: OpaquePointer?, q: OpaquePointer?
        defer { sqlite3_finalize(q); sqlite3_close(db) }
        let changed = BadBook("This version of Apple Books keeps your place differently, so progress is paused. Books still sync.")
        guard sqlite3_open_v2(dir.appendingPathComponent(n).path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw BadBook("TomeDrop cannot read your place in Apple Books")
        }
        sqlite3_busy_timeout(db, 2000)
        guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else {
            throw sqlite3_errcode(db) == SQLITE_ERROR ? changed : BadBook("Apple Books is busy")
        }
        var out: [[String]] = []
        while true {
            switch sqlite3_step(q) {
            case SQLITE_ROW: out.append((0..<sqlite3_column_count(q)).map { sqlite3_column_text(q, $0).map { String(cString: $0) } ?? "" })
            case SQLITE_DONE: return out
            default: throw BadBook("Apple Books is busy")
            }
        }
    }
    /// The current place in each book, by file name.
    private static func applePlaces() throws -> [String: Place] {
        var files: [String: String] = [:], out: [String: Place] = [:]
        for r in try rows("BKLibrary", "SELECT ZASSETID, ZPATH FROM ZBKLIBRARYASSET WHERE ZPATH IS NOT NULL") {
            files[r[0]] = (r[1] as NSString).lastPathComponent
        }
        for r in try rows("AEAnnotation", """
            SELECT ZANNOTATIONASSETID, ZANNOTATIONLOCATION, ZANNOTATIONMODIFICATIONDATE FROM ZAEANNOTATION
            WHERE ZANNOTATIONTYPE = 3 AND ZANNOTATIONDELETED = 0 AND ZANNOTATIONLOCATION LIKE 'epubcfi(%'
            ORDER BY ZANNOTATIONMODIFICATIONDATE
            """) {
            if let f = files[r[0]] { out[f.precomposedStringWithCanonicalMapping] = Place(asset: r[0], cfi: r[1], at: (Double(r[2]) ?? 0) + 978_307_200) }
        }
        return out
    }

    // MARK: Syncing

    func run() {
        guard locked({ set.on }), running.try() else { return }
        defer { running.unlock() }
        do {
            let places = try Self.applePlaces(), s = locked { set }
            var trouble = ""
            let books = lib.shared().compactMap { b -> (Book, URL, Place)? in
                guard b.ext == "epub", let folder = b.apple.first,
                      let p = places[folder.lastPathComponent.precomposedStringWithCanonicalMapping] else { return nil }
                return (b, folder, p)
            }
            for (i, (b, folder, p)) in books.sorted(by: { $0.2.at > $1.2.at }).enumerated() {
                // Books nobody has opened lately, here or on an e-reader, are left alone.
                guard s.copies[b.id] != nil || Date().timeIntervalSince1970 - p.at < 60 * 86400 else { continue }
                if let c = locked({ checked[b.id] }), c.cfi == p.cfi, Date().timeIntervalSince(c.at) < (i < 5 ? 30 : 300) { continue }  // the latest reads every round
                do { try autoreleasepool { try sync(b, folder, p, s) } } catch let e as Stop { throw e.why } catch {
                    trouble = "\(b.info.title): \(error.localizedDescription)"
                }
                locked { checked[b.id] = (p.cfi, Date()) }
            }
            locked { problem = trouble; lastSync = Date().timeIntervalSince1970 }
        } catch { locked { problem = error.localizedDescription } }
    }
    private struct Stop: Error { let why: BadBook }  // no point trying the other books

    private func sync(_ b: Book, _ folder: URL, _ p: Place, _ s: Settings) throws {
        let current = try Self.koreaderName(lib.file(for: b))
        let names = (s.copies[b.id] ?? []).filter { $0 != current } + [current]
        var newest: (progress: String, device: String, id: String, percent: Double, at: Double)?, held: [String: String] = [:]
        for n in names {
            let r: (code: Int, body: [String: Any])
            do { r = try call(s, "GET", "/syncs/progress/\(n)") } catch let e as BadBook { throw Stop(why: e) }
            if r.code == 401 { throw Stop(why: BadBook("The sync server did not accept your login. Sign in again.")) }
            guard r.code == 200 || r.code == 404 else { throw Stop(why: BadBook("The sync server had a problem (\(r.code))")) }
            guard let x = r.body["progress"] as? String else { continue }
            held[n] = x
            let at = (r.body["timestamp"] as? NSNumber)?.doubleValue ?? 0
            if at > newest?.at ?? -1 {
                newest = (x, r.body["device"] as? String ?? "E-reader", r.body["device_id"] as? String ?? "",
                          (r.body["percentage"] as? NSNumber)?.doubleValue ?? 0, at)
            }
        }
        let book = try Positions(folder), mine = try book.fromApple(p.cfi), here = try book.measure(mine)
        if let r = newest, r.id != Self.deviceID {
            guard let spot = try? book.fromKOReader(r.progress) else {
                if r.at > p.at { throw BadBook("\(r.device) sent a place TomeDrop cannot read, so it was left alone") }
                return try push()
            }
            // The two apps break pages differently, so within about a page is the same place.
            // Continuing starts early and Books saves the top of the page, so being somewhat behind then is no news either.
            let ahead = try book.measure(spot).at - here.at
            let same = abs(ahead) < 1500 || (0..<8000).contains(ahead) && s.resumed?[b.id] == r.at
            if same || r.at > p.at {
                let cfi = try book.toApple(spot)
                return locked { waiting[b.id] = same ? nil : Remote(device: r.device, cfi: cfi, percent: r.percent, at: r.at, asset: p.asset, folder: folder) }
            }
        }
        try push()

        func push() throws {
            locked { waiting[b.id] = nil }
            let from = try book.recap(mine, Self.early), at = try book.measure(from), progress = try book.toKOReader(from)
            for n in names where held[n] != progress {
                // Someone may have signed out or switched servers meanwhile.
                guard locked({ set.on && set.server == s.server && set.user == s.user }) else { return }
                let r = try call(s, "PUT", "/syncs/progress", ["document": n, "progress": progress, "percentage": Double(at.at) / Double(at.of),
                                                               "device": Self.device, "device_id": Self.deviceID])
                guard (200...202).contains(r.code) else { throw BadBook("the sync server did not save your place (\(r.code))") }
            }
        }
    }

    /// Opens the book where the e-reader left off. Books then saves that as its own place.
    func resume(_ id: String) throws -> String {
        guard let r = locked({ waiting[id] }) else { throw BadBook("There is no newer place for that book") }
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/:!(),")
        let early = try? { () throws -> String in
            let book = try Positions(r.folder)
            return try book.toApple(book.recap(book.fromApple(r.cfi), Self.early))
        }()
        guard let at = (early ?? r.cfi).addingPercentEncoding(withAllowedCharacters: ok), let asset = r.asset.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let link = URL(string: "ibooks://assetid/\(asset)#\(at)") else { throw BadBook("That place could not be opened") }
        #if TESTING
        try link.absoluteString.write(toFile: ProcessInfo.processInfo.environment["TOMEDROP_TEST_DIR"]! + "/link", atomically: true, encoding: .utf8)
        #else
        guard NSWorkspace.shared.open(link) else { throw BadBook("Apple Books did not open") }
        #endif
        locked { waiting[id] = nil; checked[id] = nil; set.resumed = (set.resumed ?? [:]).merging([id: r.at]) { $1 }; try? save() }
        return "Opening in Apple Books. Turn a page, then close the book, so your iPhone gets the new place."
    }
}
